import Foundation

/// The numbered choices an agent is waiting on, read off the pane's
/// screen: a permission prompt ("1. Yes  2. Yes, and don't ask again
/// 3. No") or a question with options. The agent takes a digit key as the
/// choice, so each option can be a button on a phone, where the digits sit
/// behind a keyboard that covers the question.
nonisolated enum AgentPromptOptions {
  struct Option: Equatable, Identifiable, Sendable {
    let number: Int
    let title: String

    var id: Int { number }
  }

  /// The options of the prompt lowest on the screen, or none when the
  /// screen shows no prompt. A prompt is a run of lines numbered from 1,
  /// one of which carries the selection cursor; that cursor is what tells
  /// it from a numbered list in the agent's answer. Lines between the
  /// options (descriptions, rules) are skipped.
  static func options(in lines: [String]) -> [Option] {
    let found = lines.compactMap(parse)
    guard var index = found.indices.last else { return [] }
    var run = [found[index]]
    while run[0].option.number > 1, index > 0, found[index - 1].option.number == run[0].option.number - 1 {
      index -= 1
      run.insert(found[index], at: 0)
    }
    guard run[0].option.number == 1, run.count > 1, run.contains(where: \.hasCursor) else { return [] }
    // A digit key picks 1 to 9 only.
    return run.map(\.option).filter { $0.number <= 9 }
  }

  /// The marks agents draw before the selected option.
  private static let cursors: Set<Character> = ["❯", "›", ">", "▶", "▸", "→"]
  /// The sides of a box drawn around the prompt.
  private static let borders: Set<Character> = ["│", "┃", "|", "║"]

  private static func parse(_ line: String) -> (option: Option, hasCursor: Bool)? {
    // A cell never written reads as NUL.
    var rest = Substring(line.replacing("\0", with: " "))
    func trim() { rest = rest.drop(while: \.isWhitespace) }
    trim()
    if let first = rest.first, borders.contains(first) {
      rest = rest.dropFirst()
      trim()
    }
    var hasCursor = false
    if let first = rest.first, cursors.contains(first) {
      hasCursor = true
      rest = rest.dropFirst()
      trim()
    }
    let digits = rest.prefix(while: \.isASCIIDigit)
    guard !digits.isEmpty, digits.count <= 2, let number = Int(digits) else { return nil }
    rest = rest.dropFirst(digits.count)
    guard rest.first == ".", rest.dropFirst().first == " " else { return nil }
    rest = rest.dropFirst()
    var title = rest.trimmingCharacters(in: .whitespaces)
    if let last = title.last, borders.contains(last) {
      title = title.dropLast().trimmingCharacters(in: .whitespaces)
    }
    guard !title.isEmpty else { return nil }
    return (Option(number: number, title: title), hasCursor)
  }
}

private extension Character {
  nonisolated var isASCIIDigit: Bool { isASCII && isNumber }
}
