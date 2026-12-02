import CodansCore
import Foundation

extension IPC {
  /// `pane.attachStream` params. A streaming call: the server answers with
  /// `TerminalStreamFrame`s until either side closes. Attaching is
  /// read-only — it never sizes the pane or types into it.
  public struct PaneAttachStreamRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    /// Scrollback rows above the screen to include in each `reset`
    /// snapshot. Nil takes the server default; the server clamps it.
    public let scrollbackRows: Int?
    /// How long the server may hold output to batch it into one frame.
    /// Nil takes the server default; the server clamps it.
    public let coalesceMillis: Int?
    /// The caller's own grid, for a caller that may type: the Mac opens a
    /// terminal seat for it at the pane's session, so the pane can be laid
    /// out for the caller's screen while it leads (protocol minor 4). Nil
    /// keeps the stream a pure mirror of the Mac's grid.
    public let seat: TerminalGridSize?
    /// Whether that seat takes the lead as it opens.
    public let claim: TerminalSizeClaim?

    public init(
      paneID: PaneID, scrollbackRows: Int? = nil, coalesceMillis: Int? = nil,
      seat: TerminalGridSize? = nil, claim: TerminalSizeClaim? = nil
    ) {
      self.paneID = paneID
      self.scrollbackRows = scrollbackRows
      self.coalesceMillis = coalesceMillis
      self.seat = seat
      self.claim = claim
    }
  }

  /// A terminal grid in cells.
  public struct TerminalGridSize: Codable, Equatable, Hashable, Sendable {
    public let cols: Int
    public let rows: Int

    public init(cols: Int, rows: Int) {
      self.cols = cols
      self.rows = rows
    }

    /// The range a seat may ask for; outside it the request is invalid.
    public static let colsRange = 10...500
    public static let rowsRange = 4...300

    public var isValid: Bool { Self.colsRange.contains(cols) && Self.rowsRange.contains(rows) }
  }

  /// When a terminal seat takes the lead, and with it the pane's size.
  public enum TerminalSizeClaim: String, Codable, Equatable, Sendable {
    /// Only once the caller types.
    case never
    /// At once when nobody is at the Mac (idle, locked, or the pane is not
    /// open there); otherwise once the caller types.
    case auto
    /// At once.
    case now

    public init(from decoder: Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      // A kind from a newer caller takes the lead no sooner than typing.
      self = TerminalSizeClaim(rawValue: raw) ?? .never
    }
  }

  /// `pane.setStreamSize` params: the caller's seat grid changed.
  public struct PaneSetStreamSizeRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    public let size: TerminalGridSize

    public init(paneID: PaneID, size: TerminalGridSize) {
      self.paneID = paneID
      self.size = size
    }
  }

  /// `pane.claimSize` params: take the lead (and the pane's size) now, or
  /// give it back to the Mac.
  public struct PaneClaimSizeRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    public let claim: Bool

    public init(paneID: PaneID, claim: Bool) {
      self.paneID = paneID
      self.claim = claim
    }
  }

  /// `pane.input` params: bytes the caller encoded for the terminal, typed
  /// through its seat. `data` is base64; at most 64 KiB decoded.
  public struct PaneInputRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    public let data: String

    public static let maxBytes = 64 * 1024

    public init(paneID: PaneID, bytes: Data) {
      self.paneID = paneID
      self.data = bytes.base64EncodedString()
    }

    public var bytes: Data? { Data(base64Encoded: data) }
  }

  /// How faithfully a `reset` snapshot reproduces the Mac's terminal.
  public enum TerminalStreamFidelity: String, Codable, Equatable, Sendable {
    /// Cursor, modes and screen exactly as the Mac has them.
    case exact
    /// Screen text and colours, but the cursor or modes may be off. Sent
    /// when the pane's session predates the observer protocol.
    case approximate
  }

  /// The colours the Mac draws its terminals with, resolved against its
  /// current light or dark appearance, so a mirror can match them.
  /// Colours are `#RRGGBB`.
  public struct TerminalTheme: Codable, Equatable, Hashable, Sendable {
    public let background: String
    public let foreground: String
    /// Nil when the Mac's cursor has no fixed colour (it follows the
    /// cell); a mirror then draws it in the foreground colour.
    public let cursor: String?
    /// The 16 ANSI colours, in index order.
    public let palette: [String]

    public init(background: String, foreground: String, cursor: String? = nil, palette: [String]) {
      self.background = background
      self.foreground = foreground
      self.cursor = cursor
      self.palette = palette
    }

    public static let paletteCount = 16

    /// `#RRGGBB` for 8-bit components.
    public static func hex(r: UInt8, g: UInt8, b: UInt8) -> String {
      String(format: "#%02X%02X%02X", r, g, b)
    }

    /// The components of a `#RRGGBB` colour, or nil when it is not one.
    public static func components(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
      // The digits are checked first: `UInt32(_:radix:)` also takes a sign.
      let digits = hex.dropFirst()
      guard hex.hasPrefix("#"), digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit),
        let value = UInt32(digits, radix: 16)
      else { return nil }
      return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
    }

    /// Whether every colour parses and the palette is complete. A mirror
    /// ignores a theme that is not valid rather than drawing part of it.
    public var isValid: Bool {
      var colors = palette
      colors.append(background)
      colors.append(foreground)
      if let cursor { colors.append(cursor) }
      return palette.count == Self.paletteCount && colors.allSatisfy { Self.components($0) != nil }
    }
  }

  /// What one `pane.attachStream` frame carries.
  public enum TerminalStreamPayload: Equatable, Sendable {
    /// The Mac's terminal colours: sent before the first `reset`, before
    /// each later one, and whenever they change (a new theme, or the Mac
    /// switching between light and dark). Not tied to an epoch.
    case theme(TerminalTheme)
    /// Reset the emulator to a blank `cols`×`rows` screen; the `output`
    /// frames that follow repaint it and then continue live.
    case reset(cols: Int, rows: Int, fidelity: TerminalStreamFidelity)
    /// Raw terminal bytes, in order.
    case output(Data)
    /// The pane's grid changed size at this point in the byte stream.
    case resized(cols: Int, rows: Int)
    /// Sent after a quiet period so a client can detect a half-open link.
    case heartbeat
    /// The pane's session ended; no frames follow.
    case exited(reason: String, exitCode: Int?)
    /// A kind this build does not know, from a newer server. Clients
    /// ignore it instead of failing the stream.
    case unknown(kind: String)

    public var kind: String {
      switch self {
      case .theme: return "theme"
      case .reset: return "reset"
      case .output: return "output"
      case .resized: return "resized"
      case .heartbeat: return "heartbeat"
      case .exited: return "exited"
      case .unknown(let kind): return kind
      }
    }
  }

  /// One `pane.attachStream` frame. Flat on the wire, discriminated by
  /// `kind`: `{"v": 1, "seq": 7, "epoch": 1, "kind": "output", "data": "<base64>"}`.
  /// A `theme` frame nests its colours under `theme`.
  ///
  /// `seq` increases by one per frame. `epoch` increases whenever the
  /// server had to drop output it could not deliver in time; every frame
  /// of a new epoch comes after a fresh `reset`, so a client never
  /// renders a stream with a hole in it.
  public struct TerminalStreamFrame: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let v: Int
    public let seq: Int
    public let epoch: Int
    public let payload: TerminalStreamPayload

    public init(seq: Int, epoch: Int, payload: TerminalStreamPayload, v: Int = Self.currentVersion) {
      self.v = v
      self.seq = seq
      self.epoch = epoch
      self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
      case v, seq, epoch, kind, cols, rows, fidelity, data, reason, exitCode, theme
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      v = try c.decodeIfPresent(Int.self, forKey: .v) ?? Self.currentVersion
      seq = try c.decode(Int.self, forKey: .seq)
      epoch = try c.decode(Int.self, forKey: .epoch)
      let kind = try c.decode(String.self, forKey: .kind)
      switch kind {
      case "theme":
        payload = .theme(try c.decode(TerminalTheme.self, forKey: .theme))
      case "reset":
        // An unknown fidelity from a newer server is at best approximate.
        let fidelity = try c.decodeIfPresent(String.self, forKey: .fidelity)
          .flatMap(TerminalStreamFidelity.init(rawValue:)) ?? .approximate
        payload = .reset(
          cols: try c.decode(Int.self, forKey: .cols),
          rows: try c.decode(Int.self, forKey: .rows),
          fidelity: fidelity)
      case "output":
        let encoded = try c.decode(String.self, forKey: .data)
        guard let data = Data(base64Encoded: encoded) else {
          throw DecodingError.dataCorruptedError(
            forKey: .data, in: c, debugDescription: "output data is not base64")
        }
        payload = .output(data)
      case "resized":
        payload = .resized(
          cols: try c.decode(Int.self, forKey: .cols),
          rows: try c.decode(Int.self, forKey: .rows))
      case "heartbeat":
        payload = .heartbeat
      case "exited":
        payload = .exited(
          reason: try c.decode(String.self, forKey: .reason),
          exitCode: try c.decodeIfPresent(Int.self, forKey: .exitCode))
      default:
        payload = .unknown(kind: kind)
      }
    }

    public func encode(to encoder: Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(v, forKey: .v)
      try c.encode(seq, forKey: .seq)
      try c.encode(epoch, forKey: .epoch)
      try c.encode(payload.kind, forKey: .kind)
      switch payload {
      case .theme(let theme):
        try c.encode(theme, forKey: .theme)
      case .reset(let cols, let rows, let fidelity):
        try c.encode(cols, forKey: .cols)
        try c.encode(rows, forKey: .rows)
        try c.encode(fidelity, forKey: .fidelity)
      case .output(let data):
        try c.encode(data.base64EncodedString(), forKey: .data)
      case .resized(let cols, let rows):
        try c.encode(cols, forKey: .cols)
        try c.encode(rows, forKey: .rows)
      case .exited(let reason, let exitCode):
        try c.encode(reason, forKey: .reason)
        try c.encodeIfPresent(exitCode, forKey: .exitCode)
      case .heartbeat, .unknown:
        break
      }
    }
  }
}
