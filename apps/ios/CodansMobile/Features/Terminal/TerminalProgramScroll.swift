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

  /// Wheel reports waiting to be typed, as a net count of rows.
  ///
  /// Wheel reports commute: three rows up and one down scroll the program
  /// two rows up in whichever order they arrive. So rows that have not left
  /// yet are kept as one signed count, and a swipe back and forth on a slow
  /// connection sends where the finger is, not everything it did.
  struct Pending: Equatable, Sendable {
    /// The most rows kept waiting: on a stalled connection the program
    /// must not run on for screens once the reports get through.
    static let maxRows = 96

    private(set) var rows = 0
    private var wheelUp: String?
    private var wheelDown: String?

    /// Adds `rows` (positive toward earlier content) and remembers `wheel`,
    /// one report for that direction.
    mutating func add(rows added: Int, wheel: String) {
      guard added != 0 else { return }
      if added > 0 { wheelUp = wheel } else { wheelDown = wheel }
      rows = max(-Self.maxRows, min(Self.maxRows, rows + added))
    }

    /// The reports for every waiting row, which then wait no more; nil when
    /// none do.
    mutating func take() -> String? {
      defer { rows = 0 }
      guard rows != 0, let wheel = rows > 0 ? wheelUp : wheelDown else { return nil }
      return String(repeating: wheel, count: abs(rows))
    }

    mutating func clear() {
      rows = 0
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
