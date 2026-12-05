import Foundation

/// One row of an agent's conversation, read from the agent's own session
/// record so another device can show the conversation as a chat rather
/// than as a terminal. The text is the agent's and the user's own: only
/// display it, never interpret it.
///
/// Flat, with `kind` as a plain string, so a kind added by a newer Mac
/// still decodes on an older phone (which then skips the row).
public nonisolated struct AgentTranscriptItem: Codable, Equatable, Sendable, Identifiable {
  public nonisolated enum Kind: String, Sendable, CaseIterable {
    /// What the user sent.
    case user
    /// The agent's answer, as Markdown.
    case assistant
    /// The agent asked to run a tool.
    case toolCall
    /// What a tool returned; `toolUseID` names its call.
    case toolResult
    /// A turn marker that is neither side's words (an interruption).
    case notice
  }

  /// Stable across reads of the same record: the record's id plus the
  /// position of the block inside it.
  public let id: String
  public let kind: String
  /// The prompt, the answer, the tool's output or the notice.
  public let text: String?
  public let toolUseID: String?
  public let toolName: String?
  /// What the tool was asked to do, in one line: the command, the file,
  /// the pattern.
  public let toolSummary: String?
  /// A unified diff of what an edit changed, when the record carries one.
  public let diff: String?
  public let isError: Bool?
  /// `text` or `diff` was cut to its size limit.
  public let isTruncated: Bool?
  /// ISO 8601, as the agent wrote it.
  public let timestamp: String?

  public init(
    id: String,
    kind: Kind,
    text: String? = nil,
    toolUseID: String? = nil,
    toolName: String? = nil,
    toolSummary: String? = nil,
    diff: String? = nil,
    isError: Bool? = nil,
    isTruncated: Bool? = nil,
    timestamp: String? = nil
  ) {
    self.id = id
    self.kind = kind.rawValue
    self.text = text
    self.toolUseID = toolUseID
    self.toolName = toolName
    self.toolSummary = toolSummary
    self.diff = diff
    self.isError = isError
    self.isTruncated = isTruncated
    self.timestamp = timestamp
  }

  /// Nil for a kind this build does not know.
  public var knownKind: Kind? { Kind(rawValue: kind) }
}
