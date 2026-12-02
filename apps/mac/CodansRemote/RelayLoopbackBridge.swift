import CodansIPC
import Foundation
import Network
import os

/// The phone's end of the relay: a TCP listener on 127.0.0.1 whose every
/// accepted connection becomes one relay session to the Mac. The caller
/// dials the listener with its ordinary TLS-PSK `NWConnection`, so the
/// handshake and everything after it run end to end through the relay
/// (design doc D56).
///
/// The relay answers a refused session with an HTTP status (and a reason
/// header) before the WebSocket upgrade; the bridge keeps the last one,
/// because to the TLS connection it only looks like a dropped socket.
public final class RelayLoopbackBridge: @unchecked Sendable {
  private let relay: RemoteRelayCoordinates
  private let token: String
  private let urlSession: URLSession
  private let queue = DispatchQueue(label: "com.gumpw.codans.remote.relay-bridge")
  private let state = OSAllocatedUnfairLock<State>(initialState: State())
  private let logger = Logger(subsystem: "com.gumpw.codans.remote", category: "relay-bridge")

  private struct State {
    var listener: NWListener?
    var pipes: [ObjectIdentifier: RelayPipe] = [:]
    var lastRefusal: Refusal?
    var stopped = false
  }

  public init(relay: RemoteRelayCoordinates, token: String, urlSession: URLSession = .shared) {
    self.relay = relay
    self.token = token
    self.urlSession = urlSession
  }

  /// Why a relay session did not carry a connection.
  public struct Refusal: Equatable, Sendable {
    /// The HTTP status the relay refused the upgrade with (403 not
    /// allowed, 404 Mac away, 429 rate limited), the close code it ended an
    /// accepted session with because the Mac did not take it (4502
    /// unreachable, 4503 rejected, 4504 no answer), or `unreachable` when
    /// the relay itself never answered.
    public var code: Int
    /// The relay's own word for it; nil from a relay that sends none.
    public var reason: RemoteRelay.RefusalReason?
    /// When the Mac was last on the relay, if the relay said.
    public var lastSeen: Date?

    public init(code: Int, reason: RemoteRelay.RefusalReason? = nil, lastSeen: Date? = nil) {
      self.code = code
      self.reason = reason
      self.lastSeen = lastSeen
    }

    /// Reads a finished session: `status` and the two header values from
    /// the upgrade's HTTP response (nil without one), `closeCode` and
    /// `closeReason` from the relay's close frame. Nil when the relay
    /// refused nothing.
    public static func from(
      status: Int?, reasonHeader: String?, lastSeenHeader: String?, closeCode: Int?, closeReason: String?
    ) -> Refusal? {
      guard let status else { return Refusal(code: RelayLoopbackBridge.unreachable) }
      guard status == 101 else {
        return Refusal(
          code: status,
          reason: reasonHeader.flatMap(RemoteRelay.RefusalReason.init(rawValue:)),
          lastSeen: lastSeenHeader.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)))
      }
      guard let closeCode, RelayLoopbackBridge.macCloseCodes.contains(closeCode) else { return nil }
      return Refusal(
        code: closeCode,
        reason: closeCode == RemoteRelay.macRefusedCloseCode
          ? closeReason.flatMap(RemoteRelay.RefusalReason.init(rawValue:)) : nil)
    }
  }

  /// Why the most recent relay session did not carry a connection, nil
  /// when none failed that way. Cleared by every new session.
  public var lastRefusal: Refusal? { state.withLock { $0.lastRefusal } }

  /// `lastRefusal` when the relay gave no HTTP answer at all: no network,
  /// DNS or TLS failure, or the relay is down.
  public static let unreachable = 0

  /// The close codes the relay uses when the Mac does not take a session.
  public static let macCloseCodes: ClosedRange<Int> = 4500...4599

  /// Starts listening and returns the loopback endpoint to dial.
  public func start() async throws -> NWEndpoint {
    guard let connectURL = RemoteRelay.connectURL(relay) else { throw BridgeError.invalidRelay }
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in
      self?.accept(connection, url: connectURL)
    }
    state.withLock { $0.listener = listener }

    let port = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<NWEndpoint.Port, Error>) in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let resume: @Sendable (Result<NWEndpoint.Port, Error>) -> Void = { result in
        let isFirst = resumed.withLock { done in
          defer { done = true }
          return !done
        }
        guard isFirst else { return }
        continuation.resume(with: result)
      }
      listener.stateUpdateHandler = { listenerState in
        switch listenerState {
        case .ready:
          if let port = listener.port { resume(.success(port)) }
        case .failed(let error):
          resume(.failure(error))
        case .cancelled:
          resume(.failure(BridgeError.stopped))
        default:
          break
        }
      }
      listener.start(queue: queue)
    }
    return .hostPort(host: "127.0.0.1", port: port)
  }

  /// Stops listening and ends every relayed session.
  public func stop() {
    let (listener, pipes) = state.withLock { state -> (NWListener?, [RelayPipe]) in
      state.stopped = true
      defer {
        state.listener = nil
        state.pipes = [:]
      }
      return (state.listener, Array(state.pipes.values))
    }
    listener?.cancel()
    for pipe in pipes { pipe.cancel() }
  }

  private func accept(_ connection: NWConnection, url: URL) {
    let socket = urlSession.webSocketTask(with: RemoteRelay.request(url, bearer: token))
    let pipe = RelayPipe(connection: connection, socket: socket, queue: queue)
    let key = ObjectIdentifier(pipe)
    let accepted = state.withLock { state -> Bool in
      guard !state.stopped else { return false }
      state.pipes[key] = pipe
      // A new attempt: an earlier refusal no longer explains anything.
      state.lastRefusal = nil
      return true
    }
    guard accepted else {
      connection.cancel()
      return
    }
    pipe.start { [weak self, weak pipe] in
      let response = socket.response as? HTTPURLResponse
      let refusal = Refusal.from(
        status: response?.statusCode,
        reasonHeader: response?.value(forHTTPHeaderField: RemoteRelay.reasonHeader),
        lastSeenHeader: response?.value(forHTTPHeaderField: RemoteRelay.lastSeenHeader),
        closeCode: pipe?.relayCloseCode, closeReason: pipe?.relayCloseReason)
      self?.state.withLock { state in
        state.pipes[key] = nil
        if let refusal { state.lastRefusal = refusal }
      }
      if let refusal {
        self?.logger.notice(
          "relay session failed: \(refusal.code, privacy: .public) \(refusal.reason?.rawValue ?? "-", privacy: .public)")
      }
    }
  }

  public enum BridgeError: Error {
    case invalidRelay
    case stopped
  }
}
