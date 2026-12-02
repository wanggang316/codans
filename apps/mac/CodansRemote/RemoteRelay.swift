import CodansIPC
import CryptoKit
import Foundation
import Security

/// The relay that carries gateway connections from outside the LAN. It
/// pairs a phone's WebSocket with the Mac's and forwards bytes; the TLS-PSK
/// session runs end to end inside, so the relay sees only ciphertext and
/// these routing credentials. See the design doc's Phase 3 (D55–D60).
public enum RemoteRelay {
  /// The production relay.
  public static let defaultURL = "wss://relay.codans.dev"

  /// Under Cloudflare's 100 s idle cut-off.
  public static let pingInterval: TimeInterval = 25

  /// How long the Mac has to answer an `incoming` session. A Mac that is
  /// there opens its half within a second or two; one that cannot serve
  /// the session says so at once (`rejectMessage`), so the wait only runs
  /// out for a Mac that vanished without a word.
  public static let sessionTimeout: TimeInterval = 5

  /// How long a relay WebSocket may receive nothing before URLSession fails
  /// it with "timed out". URLSession keeps applying a request's timeout to
  /// an open WebSocket, as an idle timer that only received data (a pong
  /// included) resets, so it must outlast the gap between two pings: a
  /// shorter one cuts every quiet but healthy socket before its first ping.
  public static let idleTimeout: TimeInterval = pingInterval * 3

  /// How long the Mac waits for the relay to accept its control connection.
  public static let openTimeout: TimeInterval = 15

  // MARK: - States and refusals

  /// What a Mac tells the relay about itself on its control connection, so
  /// a phone turned away while the Mac is gone learns why.
  public enum MacState: String, Sendable {
    case online
    /// Sent just before sleep. The relay refuses new sessions at once
    /// instead of waiting on a socket that only looks open.
    case sleeping
    /// Sent when the user turns outside access (or Remote Access) off.
    case disabled
  }

  /// Why a phone's relay session was turned away, as the relay reports it
  /// in the `reasonHeader` of a refused upgrade or, for `gatewayDown`, as
  /// the close reason of `macRefusedCloseCode`. A relay that predates the
  /// reasons sends none, and the status or close code is all there is.
  public enum RefusalReason: String, Sendable, Equatable {
    case macOffline = "mac_offline"
    case macSleeping = "mac_sleeping"
    case relayDisabled = "relay_disabled"
    case deviceNotAllowed = "device_not_allowed"
    /// The Mac registered but has not sent its list of devices yet.
    case tokensPending = "tokens_pending"
    case rateLimited = "rate_limited"
    case sessionLimit = "session_limit"
    /// The Mac is on the relay but its gateway is not listening.
    case gatewayDown = "gateway_down"
  }

  public static let reasonHeader = "X-Codans-Reason"
  /// Unix seconds of the Mac's last control connection, on a 404.
  public static let lastSeenHeader = "X-Codans-Last-Seen"
  /// The close code of a session the Mac rejected.
  public static let macRefusedCloseCode = 4503

  /// The control message announcing `state`.
  public static func stateMessage(_ state: MacState) -> String {
    #"{"type":"state","state":"\#(state.rawValue)"}"#
  }

  /// The control message turning down `session`; nil for a session ID that
  /// is not one the relay issues.
  public static func rejectMessage(session: String, reason: RefusalReason) -> String? {
    guard !session.isEmpty, session.allSatisfy(isURLSafe) else { return nil }
    return #"{"type":"reject","session":"\#(session)","reason":"\#(reason.rawValue)"}"#
  }

  // MARK: - Credentials

  /// The phone's bearer token for the relay, derived from its pairing key
  /// so a paired phone needs no new secret: HMAC-SHA256(psk, label).
  public static func phoneToken(psk: Data) -> String {
    let code = HMAC<SHA256>.authenticationCode(
      for: Data("codans-relay-token-v1".utf8), using: SymmetricKey(data: psk))
    return Data(code).base64URLEncodedString()
  }

  /// What the relay stores and compares instead of a token or secret:
  /// base64url(SHA-256(UTF-8 bytes of the bearer string)).
  public static func hash(ofBearer bearer: String) -> String {
    Data(SHA256.hash(data: Data(bearer.utf8))).base64URLEncodedString()
  }

  /// A new Mac secret: 32 random bytes.
  public static func newMacSecret() -> Data {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
    return Data(bytes)
  }

  /// The Mac's bearer string for its secret.
  public static func bearer(forMacSecret secret: Data) -> String {
    secret.base64URLEncodedString()
  }

  /// The Mac's relay ID, derived from its secret so only the secret needs
  /// storing: the first 16 bytes of SHA-256(label ‖ secret), base64url.
  /// It reveals nothing about the secret.
  public static func macID(forMacSecret secret: Data) -> String {
    var input = Data("codans-relay-mac-id-v1".utf8)
    input.append(secret)
    return Data(SHA256.hash(data: input).prefix(16)).base64URLEncodedString()
  }

  // MARK: - Endpoints

  public static func controlURL(_ relay: RemoteRelayCoordinates) -> URL? {
    endpoint(relay, "/v1/mac/\(relay.macID)/control")
  }

  public static func sessionURL(_ relay: RemoteRelayCoordinates, session: String) -> URL? {
    guard session.allSatisfy(isURLSafe) else { return nil }
    return endpoint(relay, "/v1/mac/\(relay.macID)/session/\(session)")
  }

  public static func connectURL(_ relay: RemoteRelayCoordinates) -> URL? {
    endpoint(relay, "/v1/connect/\(relay.macID)")
  }

  /// A WebSocket upgrade request carrying `bearer`. Its timeout is the
  /// socket's idle timeout for as long as it stays open (`idleTimeout`).
  public static func request(_ url: URL, bearer: String) -> URLRequest {
    var request = URLRequest(url: url, timeoutInterval: idleTimeout)
    request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    return request
  }

  private static func endpoint(_ relay: RemoteRelayCoordinates, _ path: String) -> URL? {
    guard relay.macID.allSatisfy(isURLSafe), var components = URLComponents(string: relay.url),
      components.scheme == "wss" || components.scheme == "ws"
    else { return nil }
    let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
    components.path = base + path
    return components.url
  }

  private static func isURLSafe(_ character: Character) -> Bool {
    character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
  }
}
