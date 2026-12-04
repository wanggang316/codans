import Testing

@testable import CodansMobile

/// What a long press on the terminal selects.
struct TerminalTextSelectionTests {
  private typealias Cell = TerminalTextSelection.Cell
  private typealias Span = TerminalTextSelection.Span

  private let line = Array("see https://example.com/docs/page ok\0\0\0")

  @Test
  func aPressSelectsTheWholeRunOfNonBlankCells() {
    let span = TerminalTextSelection.word(at: 10, in: line, row: 4)
    #expect(span == Span(start: Cell(col: 4, row: 4), end: Cell(col: 32, row: 4)))
    // The first and the last word reach the ends of the line's text.
    #expect(TerminalTextSelection.word(at: 0, in: line, row: 4)?.end == Cell(col: 2, row: 4))
    #expect(TerminalTextSelection.word(at: 35, in: line, row: 4)?.start == Cell(col: 34, row: 4))
  }

  @Test
  func aPressOnEmptySpaceSelectsNothing() {
    #expect(TerminalTextSelection.word(at: 3, in: line, row: 0) == nil)
    // Cells never written read as NUL.
    #expect(TerminalTextSelection.word(at: 37, in: line, row: 0) == nil)
    #expect(TerminalTextSelection.word(at: 99, in: line, row: 0) == nil)
  }

  @Test
  func aDragExtendsFromTheWordAndNeverShrinksIt() {
    let word = Span(start: Cell(col: 4, row: 4), end: Cell(col: 32, row: 4))
    #expect(word.extended(toCol: 10, row: 6) == Span(start: word.start, end: Cell(col: 10, row: 6)))
    #expect(word.extended(toCol: 50, row: 2) == Span(start: Cell(col: 50, row: 2), end: word.end))
    #expect(word.extended(toCol: 1, row: 4) == Span(start: Cell(col: 1, row: 4), end: word.end))
    #expect(word.extended(toCol: 12, row: 4) == word)
  }
}
