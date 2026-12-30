/// The cells a long press selects in the terminal: the word under the
/// finger, then everything between that word and where the finger drags.
nonisolated enum TerminalTextSelection {
  struct Cell: Equatable {
    var col: Int
    var row: Int

    static func < (lhs: Cell, rhs: Cell) -> Bool {
      lhs.row != rhs.row ? lhs.row < rhs.row : lhs.col < rhs.col
    }
  }

  /// A run of cells in reading order, both ends included.
  struct Span: Equatable {
    var start: Cell
    var end: Cell

    /// The span grown to reach a cell: the anchor word stays whole, so a
    /// drag back over it never shrinks the selection below the word.
    func extended(toCol col: Int, row: Int) -> Span {
      let cell = Cell(col: col, row: row)
      if cell < start { return Span(start: cell, end: end) }
      if end < cell { return Span(start: start, end: cell) }
      return self
    }
  }

  /// The word at `col`: the run of non-blank cells around it, which keeps a
  /// path, a URL or a commit hash in one piece. Nil on a blank cell.
  static func word(at col: Int, in characters: [Character], row: Int) -> Span? {
    guard characters.indices.contains(col), !isBlank(characters[col]) else { return nil }
    var lower = col
    var upper = col
    while lower > 0, !isBlank(characters[lower - 1]) { lower -= 1 }
    while upper < characters.count - 1, !isBlank(characters[upper + 1]) { upper += 1 }
    return Span(start: Cell(col: lower, row: row), end: Cell(col: upper, row: row))
  }

  /// An empty cell reads as NUL, not as a space.
  private static func isBlank(_ character: Character) -> Bool {
    character == " " || character == "\0" || character.isWhitespace
  }
}
