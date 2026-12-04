import CodansIPC
import CoreGraphics
import Foundation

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
    /// How long a report may go unanswered before it is given up on: a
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
    /// The way in which reports went unanswered: the transcript ends
    /// there. Travel that way shifts nothing until the program scrolls
    /// that way again or the finger turns back.
    private var stalled: CGFloat = 0
    private var stalledTravel: CGFloat = 0
    /// Set by `travel` when the shift changed by more than the finger
    /// moved it (reports were given up on): the view eases that change.
    private(set) var didJump = false

    /// Rows asked for and rows scrolled lately, each fading over
    /// `gainMemory`: their ratio is how many rows the program scrolls for
    /// one report. Claude Code scrolls up to four when reports come fast.
    private var askedLately: Double = 0
    private var scrolledLately: Double = 0
    private var fadedAt: Double = 0
    private static let gainMemory: Double = 0.3
    private static let maxGain: Double = 6
    /// Travel left on lifting, in rows, too little to ask a row for.
    private static let restingSlack: CGFloat = 0.15

    /// The most rows one update asks a program that answers for. Many
    /// reports at once are what makes Claude Code accelerate, and the next
    /// update can ask again 16 ms later.
    static let maxAnsweredRowsPerUpdate = 4

    /// Rows the program scrolls for one report, from what it did lately.
    private var gain: CGFloat {
      guard askedLately > 0.01 else { return 1 }
      let ratio = scrolledLately / askedLately
      // A report fades for as long as its answer takes to come, which
      // reads as a little more than one row each.
      return ratio < 1.3 ? 1 : CGFloat(min(Self.maxGain, ratio))
    }

    private mutating func fade(now: Double) {
      let factor = exp(-max(0, now - fadedAt) / Self.gainMemory)
      askedLately *= factor
      scrolledLately *= factor
      fadedAt = now
    }

    /// Rows asked for and not shown yet. Before the program is known to
    /// answer, a row counts as shown once it is asked for.
    private var askedRows: Int { isAnswered ? asked.reduce(0) { $0 + $1.rows } : 0 }

    /// Rows to ask for now: what the program is behind by, in reports.
    private func wantedRows(rowHeight: CGFloat) -> CGFloat {
      unshown / (gain * rowHeight) - CGFloat(askedRows)
    }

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
      didJump = expire(now: now, rowHeight: rowHeight)
      isReleased = false
      if points != 0 {
        direction = points > 0 ? 1 : -1
        if stalled != direction {
          stalled = 0
          stalledTravel = 0
        }
      }
      guard isAnswered else {
        unshown += points
        let rows = max(-maxRowsPerUpdate, min(maxRowsPerUpdate, Int((unshown / rowHeight).rounded(.towardZero))))
        return ask(rows, rowHeight: rowHeight, now: now)
      }
      if stalled != 0 {
        // At the transcript's end: rows are still asked for, in case there
        // is more by now, and the screen stays where it is.
        stalledTravel += points
        let rows = Int((stalledTravel / rowHeight).rounded(.towardZero))
        stalledTravel -= CGFloat(rows) * rowHeight
        return max(-Self.maxAnsweredRowsPerUpdate, min(Self.maxAnsweredRowsPerUpdate, rows))
      }
      unshown += points
      var rows = Int(wantedRows(rowHeight: rowHeight).rounded(.towardZero))
      // A program that scrolls several rows a report is asked once it is
      // that far behind, so its scroll brings it level with the finger
      // and not past it. But never further behind than the shift can show,
      // with nothing on the way: what it does now is learned by asking.
      if rows == 0, asked.isEmpty, abs(unshown) >= Self.maxOffsetRows * rowHeight { rows = unshown > 0 ? 1 : -1 }
      // Never against the finger: a program that ran ahead is waited for.
      if points != 0, (rows > 0) != (points > 0) { rows = 0 }
      rows = max(-Self.maxAnsweredRowsPerUpdate, min(Self.maxAnsweredRowsPerUpdate, rows))
      return ask(rows, rowHeight: rowHeight, now: now)
    }

    /// The finger lifted and nothing moves any more: the rows that bring
    /// the program to the row the finger was heading for.
    mutating func release(rowHeight: CGFloat, now: Double) -> Int {
      guard isAnswered, rowHeight > 0 else { return 0 }
      expire(now: now, rowHeight: rowHeight)
      // A program that ran ahead of the finger stays where it is: until
      // now that was not shown, and showing it now, or asking for the rows
      // back, would move the screen backward after the finger lifted.
      if unshown * direction < 0 { unshown = 0 }
      isReleased = true
      guard stalled == 0 else { return 0 }
      // The row the finger was heading for, not the nearest: the rest of
      // the shift then eases on the way the finger went, never back.
      let wanted = wantedRows(rowHeight: rowHeight)
      var rows = abs(wanted) < Self.restingSlack ? 0 : Int(wanted.rounded(direction < 0 ? .down : .up))
      // Nor are rows already on their way taken back.
      if CGFloat(rows) * direction < 0 { rows = 0 }
      return ask(rows, rowHeight: rowHeight, now: now)
    }

    /// The rows asked for on lifting brought less than the finger's travel
    /// (a program that scrolls fewer rows a report once reports slow down):
    /// what is still owed, asked for anew. Zero when nothing is.
    mutating func insist(rowHeight: CGFloat, now: Double) -> Int {
      guard isAnswered, isReleased, stalled == 0, rowHeight > 0, unshown * direction > 0 else { return 0 }
      asked.removeAll()
      return release(rowHeight: rowHeight, now: now)
    }

    private mutating func ask(_ rows: Int, rowHeight: CGFloat, now: Double) -> Int {
      guard rows != 0 else { return 0 }
      if isAnswered {
        asked.append(Report(rows: rows, time: now))
        fade(now: now)
        askedLately += Double(abs(rows))
        // What is asked for and still not shown is all the follower owes;
        // more than the shift can show is dropped.
        let limit = (Self.maxOffsetRows + CGFloat(abs(askedRows)) * gain) * rowHeight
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
      if stalled != 0, (lines > 0) == (stalled > 0) {
        // There is more that way after all. The rows it brought were not
        // travel the screen was shifted for.
        stalled = 0
        stalledTravel = 0
        return
      }
      let reportsDone = max(1, Int((CGFloat(abs(lines)) / gain).rounded()))
      fade(now: now)
      scrolledLately += Double(abs(lines))
      unshown -= CGFloat(lines) * rowHeight
      var left = lines > 0 ? reportsDone : -reportsDone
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

    /// Gives up on reports unanswered for `answerWait`: the transcript
    /// ends that way, so nothing asked for is still owed and the screen
    /// goes back. Returns whether the offset changed.
    @discardableResult
    mutating func expire(now: Double, rowHeight: CGFloat) -> Bool {
      guard isAnswered, let first = asked.first, now - first.time > Self.answerWait else { return false }
      stalled = first.rows > 0 ? 1 : -1
      stalledTravel = 0
      asked.removeAll()
      let changed = unshown != 0
      unshown = 0
      return changed
    }

    /// The swipe is over and the screen is back in place.
    mutating func rest() {
      unshown = 0
      asked.removeAll()
      direction = 0
      isReleased = false
      stalled = 0
      stalledTravel = 0
      didJump = false
    }

    /// Whether a report is still waiting for the program's scroll.
    var isWaitingForAnswer: Bool { isAnswered && !asked.isEmpty }

    /// The program changed (it left the alternate screen): nothing is
    /// known about the next one.
    mutating func forget() {
      rest()
      isAnswered = false
      askedLately = 0
      scrolledLately = 0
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
