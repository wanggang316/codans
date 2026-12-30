import CodansIPC
import Foundation

/// Which skills the New Agent page asks the Mac for: the agent and where it
/// would start. A change of any field is another list.
nonisolated struct SkillQuery: Equatable, Hashable, Sendable {
  var profileID: UUID
  var projectID: String
  /// The worktree the agent starts in. Nil for one the Mac creates first.
  var worktreeID: String?
  /// The ref a new worktree's tracked files come from.
  var sourceRef: String?
  var copyIgnored: Bool?
  var copyUntracked: Bool?
}

/// Agent Skill completion for the New Agent prompt. A phone text field does
/// not report its caret, so the call being typed is the one the prompt ends
/// with. Pure, so it is tested without a view.
nonisolated enum ComposerSkills {
  /// The skill call the prompt ends with: where it starts and the text
  /// after the prefix.
  struct Typed: Equatable {
    var start: String.Index
    var needle: String
  }

  /// The call being typed, or nil. A `leadingOnly` call is the prompt's
  /// first token; it is still being typed while nothing but a space
  /// follows the bare prefix.
  static func typed(in text: String, prefix: String, leadingOnly: Bool) -> Typed? {
    guard let prefixCharacter = prefix.first else { return nil }
    if leadingOnly {
      guard let start = text.firstIndex(where: { !$0.isWhitespace }), text[start] == prefixCharacter else {
        return nil
      }
      let token = text[start...].prefix { !$0.isWhitespace }
      guard token.endIndex == text.endIndex || token.count == 1 else { return nil }
      return Typed(start: start, needle: String(token.dropFirst()))
    }
    let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
    guard start < text.endIndex, text[start] == prefixCharacter else { return nil }
    return Typed(start: start, needle: String(text[text.index(after: start)...]))
  }

  /// The skills a typed call lists: names that start with it, names that
  /// hold it, then summaries that hold it. Everything for a bare prefix.
  static func matches(_ skills: [IPC.AgentSkillSummary], needle: String, prefix: String) -> [IPC.AgentSkillSummary] {
    let needle = needle.lowercased()
    guard !needle.isEmpty else { return skills }
    let ranked = skills.enumerated().compactMap { offset, skill -> (rank: Int, offset: Int, skill: IPC.AgentSkillSummary)? in
      let name = skill.name.lowercased()
      // The call without its prefix: `skill:name` matches as typed.
      let call = skill.call.dropFirst(prefix.count).lowercased()
      if name.hasPrefix(needle) || call.hasPrefix(needle) { return (0, offset, skill) }
      if name.contains(needle) { return (1, offset, skill) }
      if skill.summary?.lowercased().contains(needle) == true { return (2, offset, skill) }
      return nil
    }
    return ranked.sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }.map(\.skill)
  }

  /// The prompt with the typed call replaced by the skill's call and a
  /// space.
  static func completing(_ text: String, typed: Typed, with skill: IPC.AgentSkillSummary) -> String {
    let end = text[typed.start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
    let rest = text[end...].drop(while: \.isWhitespace)
    return text[..<typed.start] + skill.call + " " + rest
  }

  /// The prompt after the Skills button put the prefix where a call can
  /// start, so the list opens there: at the start for a `leadingOnly` call,
  /// else at the end, after a space when a word comes before it.
  static func insertingPrefix(_ prefix: String, into text: String, leadingOnly: Bool) -> String {
    if leadingOnly {
      let rest = text.drop(while: \.isWhitespace)
      return rest.isEmpty ? prefix : prefix + " " + rest
    }
    guard let last = text.last, !last.isWhitespace else { return text + prefix }
    return text + " " + prefix
  }
}
