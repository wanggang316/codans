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
/// The relay answers a refused session with an HTTP status before the
/// WebSocket upgrade; the bridge keeps the last one, because to the TLS
/// connection it only looks like a dropped socket.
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
    var lastRefusal: Int?
    var stopped = false
  }

  public init(relay: RemoteRelayCoordinates, token: String, urlSession: URLSession = .shared) {
    self.relay = relay
    self.token = token
    self.urlSession = urlSession
  }

  /// Why the most recent relay session did not carry a connection, nil
  /// when none failed that way. Either the HTTP status the relay refused
  /// the upgrade with (403 not allowed, 404 Mac offline, 429 rate limited),
  /// the close code it ended an accepted session with because the Mac did
  /// not take it (4502 unreachable, 4504 no answer), or `unreachable` when
  /// the relay itself never answered. Cleared by every new session.
  public var lastRefusal: Int? { state.withLock { $0.lastRefusal } }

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
      let status = (socket.response as? HTTPURLResponse)?.statusCode
      let closeCode = pipe?.relayCloseCode
      let refusal: Int?
      switch (status, closeCode) {
      case (nil, _): refusal = Self.unreachable
      case (101?, let code?) where Self.macCloseCodes.contains(code): refusal = code
      case (101?, _): refusal = nil
      case (let status?, _): refusal = status
      }
      self?.state.withLock { state in
        state.pipes[key] = nil
        if let refusal { state.lastRefusal = refusal }
      }
      if let refusal {
        self?.logger.notice("relay session failed: \(refusal, privacy: .public)")
      }
    }
  }

  public enum BridgeError: Error {
    case invalidRelay
    case stopped
  }
}
