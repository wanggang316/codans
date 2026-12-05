import CodansCore
import Foundation

extension IPC {
  /// `agent.attachTranscript` params. A streaming call: the server answers
  /// with `AgentTranscriptFrame`s until either side closes. Read-only: it
  /// never types into the pane or sizes it.
  public struct AgentAttachTranscriptRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    /// How many of the newest rows the first frame should carry at least.
    /// Nil takes the server default; the server clamps it.
    public let limit: Int?

    public init(paneID: PaneID, limit: Int? = nil) {
      self.paneID = paneID
      self.limit = limit
    }
  }

  /// `agent.readTranscript` params: one page of a pane's conversation.
  /// Without `before` it is the newest page; with it, the page that ends
  /// where an earlier page's `olderCursor` points.
  public struct AgentReadTranscriptRequest: Codable, Equatable, Sendable {
    public let paneID: PaneID
    /// The session the cursor belongs to. When the pane's agent has moved
    /// on to another session (`/clear`, a new agent) the call fails with
    /// `conflict` rather than paging through the wrong record.
    public let sessionID: String?
    public let before: Int?
    public let limit: Int?

    public init(paneID: PaneID, sessionID: String? = nil, before: Int? = nil, limit: Int? = nil) {
      self.paneID = paneID
      self.sessionID = sessionID
      self.before = before
      self.limit = limit
    }
  }

  /// Whether a pane's conversation can be shown.
  public enum AgentTranscriptState: String, Codable, Equatable, Sendable {
    /// The agent's session record is being read.
    case ready
    /// The agent runs but has written nothing yet: its record appears
    /// with the first prompt.
    case waiting
    /// There is no conversation to show; `reason` says why. The stream
    /// stays open and sends a new `reset` when that changes.
    case unavailable

    public init(from decoder: Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      // A state from a newer Mac: nothing this build can render.
      self = AgentTranscriptState(rawValue: raw) ?? .unavailable
    }
  }

  /// Why a pane has no conversation to show. A plain string on the wire:
  /// a client shows the terminal for any reason, known or not.
  public enum AgentTranscriptUnavailableReason: String, Sendable, CaseIterable {
    /// No agent runs in the pane.
    case noAgent
    /// The pane's agent keeps no record this Mac can read.
    case unsupportedAgent
    /// The agent runs on another host; its record is not on this Mac.
    case remoteHost
  }

  /// A pane's conversation at one moment: the first frame of a stream,
  /// every later `reset`, and the answer of `agent.readTranscript`.
  public struct AgentTranscriptSnapshot: Codable, Equatable, Sendable {
    public let state: AgentTranscriptState
    /// `AgentTranscriptUnavailableReason.rawValue` when `unavailable`.
    public let reason: String?
    /// `AgentKind.rawValue` of the pane's agent, when it runs one.
    public let agent: String?
    public let sessionID: String?
    /// Oldest first.
    public let items: [AgentTranscriptItem]
    /// Pass as `before` to read the page before `items`. Nil at the top
    /// of the record.
    public let olderCursor: Int?

    public init(
      state: AgentTranscriptState,
      reason: String? = nil,
      agent: String? = nil,
      sessionID: String? = nil,
      items: [AgentTranscriptItem] = [],
      olderCursor: Int? = nil
    ) {
      self.state = state
      self.reason = reason
      self.agent = agent
      self.sessionID = sessionID
      self.items = items
      self.olderCursor = olderCursor
    }
  }

  /// What one `agent.attachTranscript` frame carries.
  public enum AgentTranscriptPayload: Equatable, Sendable {
    /// Replace everything shown: the first frame, and whenever the pane's
    /// agent changes session or its record becomes readable or unreadable.
    case reset(AgentTranscriptSnapshot)
    /// Rows written since the last frame, oldest first.
    case append([AgentTranscriptItem])
    /// Sent after a quiet period so a client can detect a half-open link.
    case heartbeat
    /// A kind this build does not know, from a newer server. Clients
    /// ignore it instead of failing the stream.
    case unknown(kind: String)

    public var kind: String {
      switch self {
      case .reset: return "reset"
      case .append: return "append"
      case .heartbeat: return "heartbeat"
      case .unknown(let kind): return kind
      }
    }
  }

  /// One `agent.attachTranscript` frame. Flat on the wire, discriminated
  /// by `kind`: `{"v": 1, "seq": 3, "kind": "append", "items": [...]}`.
  /// A `reset` nests its snapshot under `snapshot`.
  public struct AgentTranscriptFrame: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let v: Int
    public let seq: Int
    public let payload: AgentTranscriptPayload

    public init(seq: Int, payload: AgentTranscriptPayload, v: Int = Self.currentVersion) {
      self.v = v
      self.seq = seq
      self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
      case v, seq, kind, snapshot, items
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      v = try c.decodeIfPresent(Int.self, forKey: .v) ?? Self.currentVersion
      seq = try c.decode(Int.self, forKey: .seq)
      let kind = try c.decode(String.self, forKey: .kind)
      switch kind {
      case "reset":
        payload = .reset(try c.decode(AgentTranscriptSnapshot.self, forKey: .snapshot))
      case "append":
        payload = .append(try c.decode([AgentTranscriptItem].self, forKey: .items))
      case "heartbeat":
        payload = .heartbeat
      default:
        payload = .unknown(kind: kind)
      }
    }

    public func encode(to encoder: Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(v, forKey: .v)
      try c.encode(seq, forKey: .seq)
      try c.encode(payload.kind, forKey: .kind)
      switch payload {
      case .reset(let snapshot):
        try c.encode(snapshot, forKey: .snapshot)
      case .append(let items):
        try c.encode(items, forKey: .items)
      case .heartbeat, .unknown:
        break
      }
    }
  }
}
