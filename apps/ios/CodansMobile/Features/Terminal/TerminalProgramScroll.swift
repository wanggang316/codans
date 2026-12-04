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

  /// Makes the screen follow the finger by the point while the program
  /// scrolls by the row.
  ///
  /// A program scrolls whole rows, a moment after it is asked. Shown as it
  /// comes, a slow swipe is a jump of one row every 50 ms and a flick's
  /// tail one every third of a second, however fast the connection: that
  /// is the stutter, and no stage of the round trip causes it. So the
  /// follower keeps `offset`, the travel the program has not shown yet, and
  /// the view shifts the screen by it. The finger moves the offset by the
  /// point; when the program's scroll arrives the rows move and the offset
  /// drops by as much in the same frame, so the screen moves only as far as
  /// the finger did.
  ///
  /// That needs to know how far the program scrolled. A program that
  /// scrolls a region (Claude Code does: `CSI n S` / `CSI n T` inside its
  /// redraw) says so in its output; one that repaints its screen does not.
  /// Until a scroll has answered a report the follower only counts rows, as
  /// `Travel` does, and the screen is not shifted.
  ///
  /// Knowing what the program did also closes the loop on what is sent. A
  /// program may scroll several rows for one report when reports come fast
  /// (Claude Code accelerates up to four): rows are asked for only while
  /// the program is behind the finger, so the screen ends where the finger
  /// put it.
  struct Follower {
    /// The furthest the screen is shifted, in rows. Past it (a slow
    /// connection, the end of the transcript) the rows jump as they come.
    static let maxOffsetRows: CGFloat = 2
    /// How long a report may go unanswered before it is taken as done: a
    /// report at the end of the transcript scrolls nothing.
    static let answerWait: Double = 0.5

    private struct Report {
      var rows: Int
      var time: Double
    }

    /// Travel the program has not shown, in points; positive when the
    /// content is due to move down (toward earlier content).
    private var unshown: CGFloat = 0
    private var asked: [Report] = []
    /// Whether the program's output says how far it scrolled.
    private(set) var isAnswered = false
    /// Which way the finger last moved: 1 toward earlier content, -1 the
    /// other way, 0 before it moved.
    private var direction: CGFloat = 0
    /// The finger lifted: what is left of the shift is being eased away.
    private var isReleased = false
    /// The most rows one update asks a program that answers for. Many
    /// reports at once are what makes Claude Code accelerate, and the next
    /// update can ask again 16 ms later.
    static let maxAnsweredRowsPerUpdate = 4

    /// Rows asked for and not shown yet. Before the program is known to
    /// answer, a row counts as shown once it is asked for.
    private var askedRows: Int { isAnswered ? asked.reduce(0) { $0 + $1.rows } : 0 }

    /// How far to shift the screen, in points.
    func offset(rowHeight: CGFloat) -> CGFloat {
      guard isAnswered else { return 0 }
      // A program that ran ahead of the finger is not pulled back: shifting
      // the screen against the finger reads as a jump the wrong way. Once
      // the finger lifted there is no such way, and the rest eases out.
      if !isReleased, unshown * direction < 0 { return 0 }
      let limit = Self.maxOffsetRows * rowHeight
      return max(-limit, min(limit, unshown))
    }

    /// The finger travelled `points` more. Returns the rows to ask the
    /// program for, positive toward earlier content.
    mutating func travel(_ points: CGFloat, rowHeight: CGFloat, now: Double) -> Int {
      guard rowHeight > 0 else { return 0 }
      expire(now: now, rowHeight: rowHeight)
      unshown += points
      isReleased = false
      if points != 0 { direction = points > 0 ? 1 : -1 }
      let wanted = (unshown - CGFloat(askedRows) * rowHeight) / rowHeight
      var rows = Int(wanted.rounded(.towardZero))
      // Never against the finger: a program that ran ahead is waited for.
      if isAnswered, points != 0, (rows > 0) != (points > 0) { rows = 0 }
      let most = isAnswered ? Self.maxAnsweredRowsPerUpdate : maxRowsPerUpdate
      rows = max(-most, min(most, rows))
      return ask(rows, rowHeight: rowHeight, now: now)
    }

    /// The finger lifted and nothing moves any more: the rows that bring
    /// the program nearest to where the finger stopped.
    mutating func release(rowHeight: CGFloat, now: Double) -> Int {
      guard isAnswered, rowHeight > 0 else { return 0 }
      expire(now: now, rowHeight: rowHeight)
      isReleased = true
      let wanted = (unshown - CGFloat(askedRows) * rowHeight) / rowHeight
      return ask(Int(wanted.rounded()), rowHeight: rowHeight, now: now)
    }

    private mutating func ask(_ rows: Int, rowHeight: CGFloat, now: Double) -> Int {
      guard rows != 0 else { return 0 }
      if isAnswered {
        asked.append(Report(rows: rows, time: now))
        // What is asked for and still not shown is all the follower owes;
        // more than the shift can show is travel at the transcript's end.
        let limit = (Self.maxOffsetRows + CGFloat(abs(askedRows))) * rowHeight
        unshown = max(-limit, min(limit, unshown))
      } else {
        // Not known to answer: the rows count as shown, as `Travel` has it,
        // and the report is kept only to recognise an answer.
        unshown -= CGFloat(rows) * rowHeight
        asked = [Report(rows: rows, time: now)]
      }
      return rows
    }

    /// The program scrolled `lines` rows, positive when the content moved
    /// down.
    mutating func scrolled(lines: Int, rowHeight: CGFloat, now: Double) {
      guard lines != 0 else { return }
      guard isAnswered else {
        // An answer is a scroll the way of a report just sent.
        if let last = asked.last, now - last.time <= Self.answerWait, (last.rows > 0) == (lines > 0) {
          isAnswered = true
          asked.removeAll()
        }
        return
      }
      unshown -= CGFloat(lines) * rowHeight
      var left = lines
      while left != 0, let first = asked.first, (first.rows > 0) == (left > 0) {
        if abs(first.rows) <= abs(left) {
          left -= first.rows
          asked.removeFirst()
        } else {
          asked[0].rows -= left
          left = 0
        }
      }
    }

    /// Takes reports unanswered for `answerWait` as done. Returns whether
    /// the offset changed.
    @discardableResult
    mutating func expire(now: Double, rowHeight: CGFloat) -> Bool {
      guard isAnswered else { return false }
      var changed = false
      while let first = asked.first, now - first.time > Self.answerWait {
        unshown -= CGFloat(first.rows) * rowHeight
        asked.removeFirst()
        changed = true
      }
      return changed
    }

    /// The swipe is over and the screen is back in place.
    mutating func rest() {
      unshown = 0
      asked.removeAll()
      direction = 0
      isReleased = false
    }

    /// Whether a report is still waiting for the program's scroll.
    var isWaitingForAnswer: Bool { isAnswered && !asked.isEmpty }

    /// The program changed (it left the alternate screen): nothing is
    /// known about the next one.
    mutating func forget() {
      rest()
      isAnswered = false
    }

    /// What a frame of program output says about scrolling.
    struct Output: Equatable {
      /// Rows the program scrolled its region by: the sum of `CSI n T`
      /// (down, positive) and `CSI n S` (up, negative).
      var lines = 0
      /// The scroll region it last set (`CSI top ; bottom r`), as 1-based
      /// rows; nil when the frame sets none.
      var region: ClosedRange<Int>?
      /// Whether it enters or leaves the alternate screen (`CSI ? 1049`):
      /// another program is about to draw.
      var switchesScreen = false
    }

    static func scrolledLines(in bytes: some Sequence<UInt8>) -> Int { read(bytes).lines }

    static func read(_ bytes: some Sequence<UInt8>) -> Output {
      var output = Output()
      // 0: ground, 1: after ESC, 2: in the parameters of a CSI.
      var state = 0
      var parameters: [Int] = []
      var hasDigits = false
      var isPrivate = false
      for byte in bytes {
        switch state {
        case 1:
          state = byte == 0x5B ? 2 : (byte == 0x1B ? 1 : 0)
          parameters = [0]
          hasDigits = false
          isPrivate = false
        case 2:
          if byte >= 0x30, byte <= 0x39 {
            parameters[parameters.count - 1] = min(parameters[parameters.count - 1] * 10 + Int(byte - 0x30), 10_000)
            hasDigits = true
          } else if byte == 0x3B, parameters.count < 4 {
            parameters.append(0)
          } else if byte == 0x3F, !hasDigits, parameters.count == 1 {
            isPrivate = true
          } else {
            let count = hasDigits ? parameters[0] : 1
            switch byte {
            case 0x54 where !isPrivate && parameters.count == 1: output.lines += count
            case 0x53 where !isPrivate && parameters.count == 1: output.lines -= count
            case 0x72 where !isPrivate && parameters.count == 2 && parameters[0] >= 1 && parameters[1] > parameters[0]:
              output.region = parameters[0]...parameters[1]
            case 0x68, 0x6C:
              if isPrivate, parameters.contains(1049) { output.switchesScreen = true }
            default: break
            }
            state = byte == 0x1B ? 1 : 0
          }
        default:
          if byte == 0x1B { state = 1 }
        }
      }
      return output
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
