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
    let found = lines.indices.compactMap { index in
      parse(lines[index]).map { joined($0, with: lines[(index + 1)...]) }
    }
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
  /// A title wraps onto no more rows than this.
  private static let maxWrappedRows = 3
  /// Cells an agent keeps free at the right edge when it wraps.
  private static let wrapSlack = 2

  private struct Line {
    var option: Option
    let hasCursor: Bool
    /// The cell where the title starts.
    let titleColumn: Int
    /// The cell after the last one the text uses, and the cells it could use.
    var usedWidth: Int
    let width: Int
  }

  /// The option with the rest of a title that wrapped. A row under the
  /// title, at the title's indent, is the title's next part only when its
  /// first word did not fit on the row above; else it is a description,
  /// which starts at the same indent.
  private static func joined(_ line: Line, with following: ArraySlice<String>) -> Line {
    var line = line
    for next in following.prefix(maxWrappedRows - 1) {
      guard parse(next) == nil else { break }
      let (cells, width) = content(of: next)
      guard let start = cells.firstIndex(where: { !$0.isWhitespace }), start == line.titleColumn,
        let end = cells.lastIndex(where: { !$0.isWhitespace })
      else { break }
      let text = String(cells[start...end])
      let firstWord = text.prefix { !$0.isWhitespace }
      guard line.usedWidth + 1 + firstWord.count > min(line.width, width) - wrapSlack else { break }
      line.option = Option(number: line.option.number, title: line.option.title + " " + text)
      line.usedWidth = end + 1
    }
    return line
  }

  /// The cells of a row inside the box's sides, when it has them, and how
  /// many cells text can use. A cell never written reads as NUL.
  private static func content(of line: String) -> (cells: [Character], width: Int) {
    var cells = line.map { $0 == "\0" ? " " : $0 }
    var width = cells.count
    if let last = cells.lastIndex(where: { !$0.isWhitespace }), borders.contains(cells[last]) {
      cells[last] = " "
      width = last
    }
    if let first = cells.firstIndex(where: { !$0.isWhitespace }), borders.contains(cells[first]) {
      cells[first] = " "
    }
    return (cells, width)
  }

  private static func parse(_ line: String) -> Line? {
    let (cells, width) = content(of: line)
    var index = cells.firstIndex { !$0.isWhitespace } ?? cells.endIndex
    func skipBlanks() { while index < cells.endIndex, cells[index].isWhitespace { index += 1 } }
    var hasCursor = false
    if index < cells.endIndex, cursors.contains(cells[index]) {
      hasCursor = true
      index += 1
      skipBlanks()
    }
    let digits = cells[index...].prefix(while: \.isASCIIDigit)
    guard !digits.isEmpty, digits.count <= 2, let number = Int(String(digits)) else { return nil }
    index += digits.count
    guard index + 1 < cells.endIndex, cells[index] == ".", cells[index + 1] == " " else { return nil }
    index += 1
    skipBlanks()
    guard index < cells.endIndex, let end = cells.lastIndex(where: { !$0.isWhitespace }) else { return nil }
    return Line(
      option: Option(number: number, title: String(cells[index...end])), hasCursor: hasCursor,
      titleColumn: index, usedWidth: end + 1, width: width)
  }
}

private extension Character {
  nonisolated var isASCIIDigit: Bool { isASCII && isNumber }
}
