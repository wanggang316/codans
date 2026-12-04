import CodansIPC
import CodansRemote
import Foundation
import Network

/// Why a remote session could not start or ended, reduced to what the UI
/// shows and what the reconnect policy needs. Equatable so reducers can keep
/// it in state and tests can assert on it.
nonisolated struct RemoteFailure: Error, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// No gateway with the paired channel is advertising on this network:
    /// the Mac is asleep, Remote Access is off, or the phone is on another
    /// network.
    case macNotFound
    /// iOS denied local-network access. Retrying cannot help until the
    /// user allows it in Settings.
    case localNetworkDenied
    /// One TLS handshake refusal from a resolved gateway. Retried, but
    /// counted: repeated refusals become `rejected`.
    case refused
    /// The Mac keeps refusing this device's key: it was removed there, or
    /// its pairing expired. Only pairing again helps.
    case rejected
    /// The Mac and this app speak incompatible protocol or app versions.
    case incompatible
    /// A phase, the whole attempt or a call ran past its deadline.
    case timeout
    /// The Mac refused the call for this device's permission.
    case forbidden
    /// The Mac cannot do this right now, e.g. type into a pane that is not
    /// open in its window.
    case unsupported
    /// The Keychain no longer holds this pairing's key.
    case missingKey
    /// The events stream ended (gateway turned off, device revoked, Mac
    /// quit, Wi-Fi hand-off).
    case streamEnded
    case other
  }

  let kind: Kind
  let message: String
  /// The raw answer behind `message`, for the connection details screen
  /// (e.g. the relay's "404 mac_sleeping"); nil when there is none.
  var detail: String?

  init(_ kind: Kind, _ message: String) {
    self.kind = kind
    self.message = message
  }

  /// Whether reconnecting with backoff can plausibly succeed. The others
  /// wait for the user: an update, a Settings change or pairing again.
  var isRetryable: Bool {
    switch kind {
    case .incompatible, .missingKey, .rejected, .localNetworkDenied: return false
    case .macNotFound, .refused, .timeout, .forbidden, .unsupported, .streamEnded, .other: return true
    }
  }

  static let streamEnded = RemoteFailure(.streamEnded, "The connection to your Mac ended.")
  /// The events stream went silent past the heartbeat deadline: the
  /// connection is presumed half-open.
  static let stalled = RemoteFailure(.streamEnded, "Your Mac stopped responding.")
  static let missingKey = RemoteFailure(
    .missingKey, "This pairing's key is missing on this device. Pair with your Mac again.")
  static let refused = RemoteFailure(.refused, "Your Mac refused this device.")
  static let rejected = RemoteFailure(
    .rejected, "Your Mac no longer accepts this device. It was removed or its pairing expired.")
  static let handshakeTimeout = RemoteFailure(.timeout, "Your Mac did not answer in time.")
  static let syncTimeout = RemoteFailure(.timeout, "Your Mac connected but sent nothing.")
  static let deadlinePassed = RemoteFailure(.timeout, "Connecting to your Mac took too long.")

  static func macNotFound(_ name: String) -> RemoteFailure {
    RemoteFailure(.macNotFound, "Couldn't find \(name) on this network.")
  }

  /// What a relay refusal means; nil when the relay refused nothing (the
  /// failure lies elsewhere). The relay's reason is the better answer; a
  /// relay that sends none leaves the status or close code to go by.
  static func relayRefusal(
    _ refusal: RelayLoopbackBridge.Refusal?, gateway: PairedGateway, now: Date = Date()
  ) -> RemoteFailure? {
    guard let refusal else { return nil }
    var failure = explain(refusal, gateway: gateway, now: now)
    failure.detail =
      refusal.code == RelayLoopbackBridge.unreachable
      ? "No answer from the relay"
      : [String(refusal.code), refusal.reason?.rawValue].compactMap { $0 }.joined(separator: " ")
    return failure
  }

  private static func explain(
    _ refusal: RelayLoopbackBridge.Refusal, gateway: PairedGateway, now: Date
  ) -> RemoteFailure {
    let name = gateway.displayName
    let lastSeen = refusal.lastSeen.map { " Last online \(Self.ago($0, now: now))." } ?? ""
    switch refusal.reason {
    case .macSleeping:
      return RemoteFailure(.macNotFound, "\(name) is asleep. Wake it to connect.\(lastSeen)")
    case .relayDisabled:
      return RemoteFailure(
        .macNotFound,
        "\(name) has access from outside its network turned off. Turn it on in Codans Settings › Remote Access, or join its network."
      )
    case .macOffline:
      return RemoteFailure(
        .macNotFound, "\(name) is offline: Codans isn't running on it, or it has no internet.\(lastSeen)")
    case .gatewayDown:
      return RemoteFailure(.macNotFound, "Remote Access isn't running on \(name) right now.")
    case .tokensPending:
      return RemoteFailure(.other, "\(name) is still signing in to the relay. Trying again shortly.")
    case .deviceNotAllowed:
      // Still retried and never counted towards `rejected`: the relay's
      // list can lag behind a pairing made while the Mac was off it, and
      // only the Mac itself can say this device is gone.
      return RemoteFailure(
        .other, "\(name) doesn't list this device with the relay. If you removed it on your Mac, pair again.")
    case .sessionLimit:
      return RemoteFailure(.other, "\(name) has too many connections open through the relay.")
    case .rateLimited:
      return RemoteFailure(.other, "The relay is busy. Trying again shortly.")
    case nil:
      return relayRefusal(code: refusal.code, gateway: gateway)
    }
  }

  /// "5 minutes ago"; "just now" under a minute, where the relay's clock
  /// and this device's may disagree by more than the gap.
  static func ago(_ date: Date, now: Date) -> String {
    guard now.timeIntervalSince(date) >= 60 else { return "just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return formatter.localizedString(for: date, relativeTo: now)
  }

  private static func relayRefusal(code: Int, gateway: PairedGateway) -> RemoteFailure {
    switch code {
    case 404:
      return RemoteFailure(
        .macNotFound,
        "\(gateway.displayName) is offline, or it doesn't allow access from outside its network.")
    case RelayLoopbackBridge.unreachable:
      return RemoteFailure(.other, "Couldn't reach the relay. Check this device's internet connection.")
    case 403:
      // The relay does not list this device's token. That is what a
      // removed device sees, but also a Mac that has not sent the relay
      // its list since this device was paired, so it is retried and never
      // counted towards `rejected`: only the Mac itself can say that.
      return RemoteFailure(
        .other,
        "The relay doesn't list this device for \(gateway.displayName). If you removed it on your Mac, pair again.")
    case let code where RelayLoopbackBridge.macCloseCodes.contains(code):
      // The relay reached out and the Mac did not take the session: it
      // just went to sleep, or Remote Access is not listening.
      return RemoteFailure(
        .macNotFound,
        "\(gateway.displayName) didn't answer. It may be asleep, or Codans isn't running on it.")
    case 429:
      return RemoteFailure(.other, "The relay is busy. Trying again shortly.")
    default:
      return RemoteFailure(.other, "The relay could not connect to \(gateway.displayName).")
    }
  }

  /// Classifies any error thrown by the remote stack.
  init(_ error: Error) {
    switch error {
    case let failure as RemoteFailure:
      self = failure
    case let client as RemoteRPCClient.ClientError:
      self = Self.classify(client)
    case RemoteHandshake.HandshakeError.timedOut:
      self = .handshakeTimeout
    case RemoteHandshake.HandshakeError.refused:
      self = .refused
    case is RemoteHandshake.HandshakeError:
      self.init(.other, "Your Mac refused the connection. If it keeps failing, pair again.")
    default:
      self.init(.other, error.localizedDescription)
    }
  }

  private static func classify(_ error: RemoteRPCClient.ClientError) -> RemoteFailure {
    switch error {
    case .protocolMismatch(let server, let client):
      return RemoteFailure(
        .incompatible,
        server > client
          ? "Your Mac runs a newer Codans. Update this app."
          : "Your Mac runs an older Codans. Update Codans on your Mac.")
    case .ipc(.versionMismatch(let client, let server)):
      return RemoteFailure(
        .incompatible, "Codans \(client) on this device cannot talk to Codans \(server) on your Mac.")
    case .ipc(.forbidden(let reason)):
      return RemoteFailure(.forbidden, reason)
    case .ipc(.unsupported(let reason)):
      return RemoteFailure(.unsupported, reason)
    case .ipc(let ipc):
      return RemoteFailure(.other, ipc.displayMessage)
    case .timeout:
      return .handshakeTimeout
    case .connectionClosed:
      return .streamEnded
    case .noResult, .decodeFailed:
      return RemoteFailure(.other, "Your Mac sent a reply this app does not understand.")
    case .writeFailed:
      return RemoteFailure(.other, "The connection to your Mac was interrupted.")
    }
  }
}
