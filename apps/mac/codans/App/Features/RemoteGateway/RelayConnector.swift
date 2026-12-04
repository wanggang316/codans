import AppKit
import CodansIPC
import CodansRemote
import Foundation
import Network
import Observation
import os

/// Keeps this Mac reachable through the relay while the user allows access
/// from outside the LAN (design doc D55–D60).
///
/// It holds the control WebSocket, tells the relay which phone tokens may
/// connect (hashes only), and for every `incoming` session opens the
/// session WebSocket plus a plain TCP connection to the gateway on
/// 127.0.0.1 and pumps bytes between them. The TLS-PSK session runs
/// inside, end to end, so the gateway sees an ordinary client.
///
/// Waking from sleep and a change of network both leave the control
/// socket dead without an error for up to a ping interval, and a backoff
/// may be running on top; either one reconnects at once instead.
///
/// The relay is also told why this Mac is about to be unreachable (going
/// to sleep, outside access turned off) and when a session cannot be
/// served, so a phone gets that answer at once instead of a timeout.
@MainActor
@Observable
final class RelayConnector {
  enum Status: Equatable {
    case off
    case connecting
    case online
    case failed(String)
  }

  private(set) var status: Status = .off
  let coordinates: RemoteRelayCoordinates

  @ObservationIgnored private let bearer: String
  @ObservationIgnored private let gatewayPort: () -> UInt16?
  @ObservationIgnored private let urlSession: URLSession
  @ObservationIgnored private var tokenHashes: [String] = []
  @ObservationIgnored private var control: URLSessionWebSocketTask?
  /// The HTTP status of the last control upgrade, to explain a refusal.
  @ObservationIgnored private var lastStatusCode: Int?
  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private var pipes: [ObjectIdentifier: RelayPipe] = [:]
  @ObservationIgnored private var pathMonitor: NWPathMonitor?
  @ObservationIgnored private var wakeObserver: NSObjectProtocol?
  @ObservationIgnored private var sleepObserver: NSObjectProtocol?
  /// The usable network path last seen, as its interface names; nil while
  /// there is none. `hasPathBaseline` is false until the monitor's first
  /// report, which describes the present and is not a change.
  @ObservationIgnored private var lastPath: String?
  @ObservationIgnored private var hasPathBaseline = false
  @ObservationIgnored private let queue = DispatchQueue(label: "com.gumpw.codans.remote.relay")
  @ObservationIgnored private let logger = Logger(subsystem: "com.gumpw.codans.remote", category: "relay")

  init(
    baseURL: String,
    secret: Data,
    gatewayPort: @escaping () -> UInt16?,
    urlSession: URLSession = .shared
  ) {
    self.coordinates = RemoteRelayCoordinates(url: baseURL, macID: RemoteRelay.macID(forMacSecret: secret))
    self.bearer = RemoteRelay.bearer(forMacSecret: secret)
    self.gatewayPort = gatewayPort
    self.urlSession = urlSession
  }

  // Explicit: a synthesized isolated deinit on an observable owned from
  // SwiftUI has crashed on release.
  deinit {}

  func start() {
    guard loop == nil else { return }
    loop = Task { [weak self] in await self?.run() }
    observeReachability()
  }

  /// Closes the control connection and every relayed session. Stopping is
  /// the user turning outside access off, which the relay is told first so
  /// phones hear "turned off" rather than "offline".
  func stop() {
    loop?.cancel()
    loop = nil
    if let control {
      // The close waits for the send, or the message would be dropped with
      // the socket.
      RelaySocket.post(RemoteRelay.stateMessage(.disabled), on: control, thenClose: true)
    }
    control = nil
    for pipe in pipes.values { pipe.cancel() }
    pipes = [:]
    pathMonitor?.cancel()
    pathMonitor = nil
    for observer in [wakeObserver, sleepObserver].compactMap({ $0 }) {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    wakeObserver = nil
    sleepObserver = nil
    hasPathBaseline = false
    lastPath = nil
    status = .off
  }

  // MARK: - Reachability

  /// Replaces the control connection now, skipping any backoff. Relayed
  /// sessions are sockets of their own and are left alone: the ones that
  /// survived keep running, the others end by themselves.
  func reconnectNow(reason: String) {
    guard loop != nil else { return }
    logger.info("relay control reconnecting: \(reason, privacy: .public)")
    loop?.cancel()
    // Cancelling the task alone does not interrupt a pending receive.
    control?.cancel(with: .goingAway, reason: nil)
    control = nil
    loop = Task { [weak self] in await self?.run() }
  }

  private func observeReachability() {
    // Network.framework and NotificationCenter call these off the main
    // actor; `@Sendable` keeps them from being inferred MainActor-isolated,
    // which would trap there.
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { @Sendable [weak self] path in
      let usable = path.status == .satisfied ? path.availableInterfaces.map(\.name).joined(separator: ",") : nil
      Task { @MainActor [weak self] in self?.pathChanged(to: usable) }
    }
    monitor.start(queue: queue)
    pathMonitor = monitor
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
    ) { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in self?.reconnectNow(reason: "woke from sleep") }
    }
    sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
    ) { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in self?.announce(.sleeping) }
    }
  }

  /// Tells the relay this Mac's state, best effort: a relay that never
  /// hears it falls back to noticing the dead socket. Waking needs no
  /// message of its own, because it replaces the control connection and a
  /// new one is online by definition.
  private func announce(_ state: RemoteRelay.MacState) {
    guard let control else { return }
    logger.info("relay state: \(state.rawValue, privacy: .public)")
    RelaySocket.post(RemoteRelay.stateMessage(state), on: control)
  }

  private func pathChanged(to usable: String?) {
    let previous = lastPath
    let isChange = hasPathBaseline && usable != previous
    lastPath = usable
    hasPathBaseline = true
    // Losing the network needs no attempt; getting one back, or another
    // one, does.
    guard isChange, usable != nil else { return }
    reconnectNow(reason: "network changed")
  }

  /// The phones allowed to connect: hashes of their relay tokens. Sent now
  /// if connected, and on every (re)connect.
  func setTokenHashes(_ hashes: [String]) {
    let sorted = hashes.sorted()
    guard sorted != tokenHashes else { return }
    tokenHashes = sorted
    guard let control else { return }
    let message = tokensMessage()
    Task {
      do {
        try await control.send(.string(message))
      } catch {
        control.cancel(with: .goingAway, reason: nil)
      }
    }
  }

  // MARK: - Control connection

  /// How long a control connection must stay online for its end to count
  /// as a drop rather than a failed attempt. Shorter ones still back off,
  /// so a relay that accepts and closes at once is not hammered.
  private static let stableAfter: Duration = .seconds(30)

  private func run() async {
    var failures = 0
    while !Task.isCancelled {
      status = .connecting
      let started = ContinuousClock.now
      do {
        try await serveControl()
        failures = 0
      } catch {
        if Task.isCancelled { break }
        // A control connection always ends by throwing, also after hours
        // online. One that held is a drop to reconnect from at once, not
        // another failure: counting it would leave every reconnect after
        // the fifth drop (sleep, a network change, a relay deploy) waiting
        // out the full backoff with the Mac unreachable.
        let held = status == .online && ContinuousClock.now - started >= Self.stableAfter
        failures = held ? 0 : failures + 1
        status = .failed(Self.describe(statusCode: lastStatusCode))
        logger.notice("relay control failed: \(String(describing: error), privacy: .public)")
      }
      if Task.isCancelled { break }
      // 1 s doubling to 30 s, with up to a quarter off so Macs behind one
      // outage do not return in lockstep.
      let base = min(30, pow(2, Double(min(failures, 5))))
      try? await Task.sleep(for: .seconds(base * Double.random(in: 0.75...1)))
    }
  }

  /// Returns when the relay closes the control connection; throws when it
  /// cannot be opened or fails.
  private func serveControl() async throws {
    guard let url = RemoteRelay.controlURL(coordinates) else { throw RelayError.invalidURL }
    // What the last attempt was answered with explains nothing about this one.
    lastStatusCode = nil
    let task = urlSession.webSocketTask(with: RemoteRelay.request(url, bearer: bearer))
    control = task
    task.resume()
    defer {
      lastStatusCode = (task.response as? HTTPURLResponse)?.statusCode
      task.cancel(with: .goingAway, reason: nil)
      if control === task { control = nil }
    }
    // The request's own timeout is the socket's idle timeout
    // (`RemoteRelay.idleTimeout`), too long to wait on a relay that does
    // not answer, so opening gets a deadline of its own.
    let openDeadline = Task {
      try await Task.sleep(for: .seconds(RemoteRelay.openTimeout))
      task.cancel(with: .goingAway, reason: nil)
    }
    defer { openDeadline.cancel() }
    // Completes once the upgrade succeeded; a refused upgrade throws here.
    try await task.send(.string(tokensMessage()))
    openDeadline.cancel()
    status = .online
    logger.info("relay control online as \(self.coordinates.macID.prefix(6), privacy: .public)…")
    let pinger = Task.detached { await RelaySocket.keepAlive(task) }
    defer { pinger.cancel() }
    while !Task.isCancelled {
      let message = try await task.receive()
      guard case .string(let text) = message,
        let notice = try? JSONDecoder().decode(ControlMessage.self, from: Data(text.utf8))
      else { continue }
      if notice.type == "incoming", let session = notice.session {
        openSession(session)
      }
    }
  }

  private func tokensMessage() -> String {
    guard let data = try? JSONEncoder().encode(TokensMessage(hashes: tokenHashes)),
      let text = String(bytes: data, encoding: .utf8)
    else { return #"{"type":"tokens","hashes":[]}"# }
    return text
  }

  // MARK: - Sessions

  private func openSession(_ session: String) {
    guard let port = gatewayPort().flatMap(NWEndpoint.Port.init(rawValue:)),
      let url = RemoteRelay.sessionURL(coordinates, session: session)
    else {
      logger.notice("relay session rejected: gateway not listening")
      // Say so, or the phone waits out the relay's session timeout.
      if let control, let message = RemoteRelay.rejectMessage(session: session, reason: .gatewayDown) {
        RelaySocket.post(message, on: control)
      }
      return
    }
    let socket = urlSession.webSocketTask(with: RemoteRelay.request(url, bearer: bearer))
    let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
    let pipe = RelayPipe(connection: connection, socket: socket, queue: queue)
    let key = ObjectIdentifier(pipe)
    pipes[key] = pipe
    pipe.start { [weak self] in
      Task { @MainActor in self?.pipes[key] = nil }
    }
  }

  // MARK: - Errors

  enum RelayError: Error {
    case invalidURL
  }

  private struct ControlMessage: Decodable {
    let type: String
    let session: String?
  }

  private struct TokensMessage: Encodable {
    var type = "tokens"
    let hashes: [String]
  }

  private static func describe(statusCode: Int?) -> String {
    switch statusCode {
    case 403: return "The relay refused this Mac"
    case 429: return "The relay is limiting connections"
    default: return "Can't reach the relay"
    }
  }
}

/// WebSocket helpers kept off the main actor: their completion handlers
/// run on URLSession's queue.
nonisolated enum RelaySocket {
  /// Pings every `RemoteRelay.pingInterval` until cancelled; a missed pong
  /// closes the socket so the control loop reconnects.
  static func keepAlive(_ task: URLSessionWebSocketTask) async {
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(RemoteRelay.pingInterval))
      if Task.isCancelled { return }
      do {
        try await ping(task)
      } catch {
        task.cancel(with: .goingAway, reason: nil)
        return
      }
    }
  }

  /// Sends `text` without waiting for it, best effort. With `thenClose`
  /// the socket is closed once the send has finished either way, so the
  /// message is not dropped with it.
  static func post(_ text: String, on task: URLSessionWebSocketTask, thenClose: Bool = false) {
    task.send(.string(text)) { _ in
      if thenClose { task.cancel(with: .goingAway, reason: nil) }
    }
  }

  static func ping(_ task: URLSessionWebSocketTask) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      // The pong handler can run more than once for one ping.
      let once = ResumeOnce(continuation)
      task.sendPing { error in
        once.resume(with: error.map { .failure($0) } ?? .success(()))
      }
    }
  }
}
