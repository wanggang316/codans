import CodansIPC
import CoreGraphics

/// A swipe over a full-screen program (less, vim, an agent's alternate
/// screen): such a screen has no scrollback to move, so the swipe scrolls
/// the program itself, as a wheel does on the Mac. A program that tracks
/// the mouse gets wheel reports; any other gets arrow keys (xterm's
/// alternate scroll).
nonisolated enum TerminalProgramScroll {
  /// Rows of travel one wheel notch stands for. Programs scroll about
  /// three lines per notch, so a report per row would outrun the finger.
  static let rowsPerWheelNotch = 3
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

  /// What `rows` of scrolling types. `carry` holds the rows that did not
  /// fill a wheel notch yet. Positive rows scroll toward earlier content.
  ///
  /// `wheel` is one wheel report in the program's mouse encoding for that
  /// direction, nil when the program does not track the mouse or the
  /// report cannot be typed as text.
  static func events(rows: Int, wheel: String?, carry: inout Int) -> [IPC.TerminalInputEvent] {
    guard rows != 0 else { return [] }
    guard let wheel else {
      carry = 0
      return Array(repeating: .press(rows > 0 ? "ArrowUp" : "ArrowDown"), count: abs(rows))
    }
    // A change of direction starts over: leftover rows the other way would
    // swallow the first rows of the new one.
    if (carry > 0) != (rows > 0) { carry = 0 }
    let total = carry + rows
    carry = total % rowsPerWheelNotch
    let notches = abs(total / rowsPerWheelNotch)
    return notches == 0 ? [] : [.text(String(repeating: wheel, count: notches))]
  }
}
