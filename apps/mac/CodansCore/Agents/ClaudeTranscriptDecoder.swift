import Foundation

/// Turns the lines of a Claude Code session record
/// (`~/.claude/projects/<dir>/<session>.jsonl`) into `AgentTranscriptItem`s.
///
/// The record is Claude Code's own file, with no format promise: every
/// field is read as optional, a line that does not parse or that this
/// decoder does not know yields nothing, and nothing here throws. Most
/// lines are not conversation at all (attachments, request records, mode
/// and cost markers); those are dropped by their `type`.
public nonisolated enum ClaudeTranscriptDecoder {
  /// Size limits, in characters. A tool can print megabytes; the chat
  /// shows the start and says it was cut.
  public static let maxMessageCharacters = 64_000
  public static let maxToolOutputCharacters = 4_000
  public static let maxDiffCharacters = 12_000
  public static let maxSummaryCharacters = 300

  /// The items of one line, in block order. Empty for a line that carries
  /// no conversation.
  public static func items(fromLine line: Data) -> [AgentTranscriptItem] {
    guard !line.isEmpty,
      let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
      let type = record["type"] as? String,
      type == "user" || type == "assistant",
      record["isSidechain"] as? Bool != true,
      let message = record["message"] as? [String: Any]
    else { return [] }
    let recordID = (record["uuid"] as? String) ?? UUID().uuidString
    let timestamp = record["timestamp"] as? String
    if type == "assistant" {
      return assistantItems(message: message, recordID: recordID, timestamp: timestamp)
    }
    // Injected context (hook output, replayed caveats, a compaction
    // summary) is written as a user turn the user never typed.
    if record["isMeta"] as? Bool == true || record["isCompactSummary"] as? Bool == true { return [] }
    return userItems(message: message, record: record, recordID: recordID, timestamp: timestamp)
  }

  // MARK: - Assistant

  private static func assistantItems(
    message: [String: Any], recordID: String, timestamp: String?
  ) -> [AgentTranscriptItem] {
    guard let blocks = message["content"] as? [[String: Any]] else { return [] }
    var items: [AgentTranscriptItem] = []
    for (index, block) in blocks.enumerated() {
      let id = "\(recordID)#\(index)"
      switch block["type"] as? String {
      case "text":
        guard let text = block["text"] as? String,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { continue }
        let (cut, truncated) = truncate(text, to: maxMessageCharacters)
        items.append(
          AgentTranscriptItem(
            id: id, kind: .assistant, text: cut, isTruncated: truncated ? true : nil, timestamp: timestamp))
      case "tool_use":
        guard let name = block["name"] as? String else { continue }
        items.append(
          AgentTranscriptItem(
            id: id, kind: .toolCall,
            toolUseID: block["id"] as? String,
            toolName: name,
            toolSummary: toolSummary(input: block["input"] as? [String: Any] ?? [:]),
            timestamp: timestamp))
      default:
        // Thinking blocks carry a signature and no text; other kinds are
        // not conversation.
        continue
      }
    }
    return items
  }

  /// What the call asks for, in one line. The first of the input's fields
  /// that names it, whatever the tool: tools come and go, their inputs
  /// share these names.
  static func toolSummary(input: [String: Any]) -> String? {
    let keys = ["command", "file_path", "notebook_path", "pattern", "path", "query", "url", "description", "prompt"]
    for key in keys {
      guard let value = input[key] as? String else { continue }
      let line = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }
      return truncate(trimmed, to: maxSummaryCharacters).text
    }
    return nil
  }

  // MARK: - User

  private static func userItems(
    message: [String: Any], record: [String: Any], recordID: String, timestamp: String?
  ) -> [AgentTranscriptItem] {
    if let text = message["content"] as? String {
      return userTextItem(text, id: "\(recordID)#0", timestamp: timestamp).map { [$0] } ?? []
    }
    guard let blocks = message["content"] as? [[String: Any]] else { return [] }
    var items: [AgentTranscriptItem] = []
    var prompt: [String] = []
    var promptIndex = 0
    for (index, block) in blocks.enumerated() {
      switch block["type"] as? String {
      case "text":
        if let text = block["text"] as? String {
          if prompt.isEmpty { promptIndex = index }
          prompt.append(text)
        }
      case "image":
        if prompt.isEmpty { promptIndex = index }
        prompt.append("[image]")
      case "tool_result":
        items.append(toolResultItem(block, record: record, id: "\(recordID)#\(index)", timestamp: timestamp))
      default:
        continue
      }
    }
    if !prompt.isEmpty,
      let item = userTextItem(prompt.joined(separator: "\n"), id: "\(recordID)#\(promptIndex)", timestamp: timestamp)
    {
      items.insert(item, at: 0)
    }
    return items
  }

  /// A typed prompt, a slash command, or the marker of an interruption.
  /// Nil for the wrappers Claude Code writes around command output and
  /// injected context.
  private static func userTextItem(_ raw: String, id: String, timestamp: String?) -> AgentTranscriptItem? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if text.hasPrefix("[Request interrupted by user") {
      return AgentTranscriptItem(id: id, kind: .notice, text: "Interrupted", timestamp: timestamp)
    }
    if let command = tagContent("command-name", in: text) {
      let arguments = tagContent("command-args", in: text) ?? ""
      let line = arguments.isEmpty ? command : "\(command) \(arguments)"
      return AgentTranscriptItem(id: id, kind: .user, text: line, timestamp: timestamp)
    }
    if let shell = tagContent("bash-input", in: text) {
      return AgentTranscriptItem(id: id, kind: .user, text: "! \(shell)", timestamp: timestamp)
    }
    guard !hiddenPrefixes.contains(where: { text.hasPrefix($0) }) else { return nil }
    let (cut, truncated) = truncate(text, to: maxMessageCharacters)
    return AgentTranscriptItem(
      id: id, kind: .user, text: cut, isTruncated: truncated ? true : nil, timestamp: timestamp)
  }

  /// What a user turn starts with when Claude Code wrote it, not the user.
  /// Named one by one: a prompt may well start with `<` (pasted markup).
  private static let hiddenPrefixes = [
    "<local-command-", "<command-message>", "<command-args>", "<system-reminder>", "<bash-stdout>", "<bash-stderr>",
    "<task-notification>", "<user-prompt-submit-hook>", "Caveat: The messages below were generated",
  ]

  private static func tagContent(_ tag: String, in text: String) -> String? {
    guard let open = text.range(of: "<\(tag)>"),
      let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex)
    else { return nil }
    let content = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    return content.isEmpty ? nil : content
  }

  private static func toolResultItem(
    _ block: [String: Any], record: [String: Any], id: String, timestamp: String?
  ) -> AgentTranscriptItem {
    let output = toolOutput(block["content"])
    let (text, textCut) = truncate(output, to: maxToolOutputCharacters)
    let patch = diff(fromToolUseResult: record["toolUseResult"])
    var diffText: String?
    var diffCut = false
    if let patch {
      let cut = truncate(patch, to: maxDiffCharacters)
      diffText = cut.text
      diffCut = cut.truncated
    }
    return AgentTranscriptItem(
      id: id, kind: .toolResult,
      text: text.isEmpty ? nil : text,
      toolUseID: block["tool_use_id"] as? String,
      diff: diffText,
      isError: block["is_error"] as? Bool == true ? true : nil,
      isTruncated: textCut || diffCut ? true : nil,
      timestamp: timestamp)
  }

  /// A tool result's content is a string or a list of blocks.
  private static func toolOutput(_ content: Any?) -> String {
    if let text = content as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    guard let blocks = content as? [[String: Any]] else { return "" }
    return blocks.compactMap { block -> String? in
      switch block["type"] as? String {
      case "text": return block["text"] as? String
      case "image": return "[image]"
      default: return nil
      }
    }
    .joined(separator: "\n")
    .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A unified diff from an edit's `structuredPatch`: the hunks as Claude
  /// Code resolved them against the file, with real line numbers.
  static func diff(fromToolUseResult result: Any?) -> String? {
    guard let result = result as? [String: Any],
      let hunks = result["structuredPatch"] as? [[String: Any]], !hunks.isEmpty
    else { return nil }
    var lines: [String] = []
    for hunk in hunks {
      guard let body = hunk["lines"] as? [String] else { continue }
      let oldStart = hunk["oldStart"] as? Int ?? 0
      let oldLines = hunk["oldLines"] as? Int ?? 0
      let newStart = hunk["newStart"] as? Int ?? 0
      let newLines = hunk["newLines"] as? Int ?? 0
      lines.append("@@ -\(oldStart),\(oldLines) +\(newStart),\(newLines) @@")
      lines.append(contentsOf: body)
    }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }

  static func truncate(_ text: String, to limit: Int) -> (text: String, truncated: Bool) {
    // `utf8.count` is O(1) for native strings: skip counting characters
    // when the text cannot be over the limit.
    guard text.utf8.count > limit, text.count > limit else { return (text, false) }
    return (String(text.prefix(limit)), true)
  }
}
