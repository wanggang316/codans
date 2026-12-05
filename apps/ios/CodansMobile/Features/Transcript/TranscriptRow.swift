import CodansCore
import Foundation

/// What the chat draws for one or two transcript items: a tool call and
/// its result are one row.
nonisolated struct TranscriptRow: Equatable, Identifiable, Sendable {
  nonisolated enum Content: Equatable, Sendable {
    case user(AgentTranscriptItem)
    case assistant(AgentTranscriptItem)
    /// `call` is nil for a result whose call is on an earlier page.
    case tool(call: AgentTranscriptItem?, result: AgentTranscriptItem?)
    case notice(String)
  }

  let id: String
  let content: Content

  /// Rows in the order of `items`, skipping kinds this build does not
  /// know. A result joins its call's row, wherever it comes after it.
  static func rows(from items: [AgentTranscriptItem]) -> [TranscriptRow] {
    var results: [String: AgentTranscriptItem] = [:]
    var calls: Set<String> = []
    for item in items {
      guard let toolUseID = item.toolUseID else { continue }
      switch item.knownKind {
      case .toolResult: if results[toolUseID] == nil { results[toolUseID] = item }
      case .toolCall: calls.insert(toolUseID)
      default: break
      }
    }
    var rows: [TranscriptRow] = []
    for item in items {
      switch item.knownKind {
      case .user:
        rows.append(TranscriptRow(id: item.id, content: .user(item)))
      case .assistant:
        rows.append(TranscriptRow(id: item.id, content: .assistant(item)))
      case .toolCall:
        let result = item.toolUseID.flatMap { results[$0] }
        rows.append(TranscriptRow(id: item.id, content: .tool(call: item, result: result)))
      case .toolResult:
        if let toolUseID = item.toolUseID, calls.contains(toolUseID) { continue }
        rows.append(TranscriptRow(id: item.id, content: .tool(call: nil, result: item)))
      case .notice:
        rows.append(TranscriptRow(id: item.id, content: .notice(item.text ?? "")))
      case nil:
        continue
      }
    }
    return rows
  }
}

/// A unified diff's lines, classified for colouring.
nonisolated enum TranscriptDiff {
  nonisolated enum LineKind: Equatable, Sendable {
    case hunk
    case added
    case removed
    case context
  }

  nonisolated struct Line: Equatable, Identifiable, Sendable {
    let id: Int
    let kind: LineKind
    let text: String
  }

  static func lines(_ diff: String) -> [Line] {
    diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
      let kind: LineKind
      if line.hasPrefix("@@") {
        kind = .hunk
      } else if line.hasPrefix("+") {
        kind = .added
      } else if line.hasPrefix("-") {
        kind = .removed
      } else {
        kind = .context
      }
      return Line(id: index, kind: kind, text: String(line))
    }
  }
}
