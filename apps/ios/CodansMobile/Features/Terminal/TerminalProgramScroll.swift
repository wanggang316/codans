import CodansIPC
import CoreGraphics

/// A swipe over a full-screen program (less, vim, an agent's alternate
/// screen): such a screen has no scrollback to move, so the swipe scrolls
/// the program itself, as a wheel does on the Mac. A program that tracks
/// the mouse gets wheel reports; any other gets arrow keys (xterm's
/// alternate scroll).
nonisolated enum TerminalProgramScroll {
  /// The most rows one drag update sends: a fling must not queue more than
  /// a couple of screens behind the finger.
  static let maxRowsPerUpdate = 24

  /// Turns points of vertical travel into whole rows, keeping the rest for
  /// the next update.
  struct Travel {
    private var remainder: CGFloat = 0

    /// Rows crossed by `points` more travel. Positive is toward earlier
    /// content (the finger moves down).
    mutating func rows(forTravel points: CGFloat, rowHeight: CGFloat) -> Int {
      guard rowHeight > 0 else { return 0 }
      remainder += points
      let rows = (remainder / rowHeight).rounded(.towardZero)
      remainder -= rows * rowHeight
      return max(-maxRowsPerUpdate, min(maxRowsPerUpdate, Int(rows)))
    }

    mutating func reset() {
      remainder = 0
    }
  }

  /// What `rows` of scrolling types: one wheel report per row, as a
  /// trackpad sends on the Mac, or one arrow key per row. Positive rows
  /// scroll toward earlier content.
  ///
  /// `wheel` is one wheel report in the program's mouse encoding for that
  /// direction, nil when the program does not track the mouse or the
  /// report cannot be typed as text.
  static func events(rows: Int, wheel: String?) -> [IPC.TerminalInputEvent] {
    guard rows != 0 else { return [] }
    guard let wheel else {
      return Array(repeating: .press(rows > 0 ? "ArrowUp" : "ArrowDown"), count: abs(rows))
    }
    return [.text(String(repeating: wheel, count: abs(rows)))]
  }
}
