import CodansIPC
import ComposableArchitecture
import Foundation
import Testing

@testable import CodansMobile

/// A swipe over a full-screen program: travel into rows, rows into arrow
/// keys or wheel reports.
@MainActor
struct TerminalProgramScrollTests {
  private static let wheelUp = "\u{1B}[<64;40;12M"

  @Test
  func travelBecomesWholeRowsAndKeepsTheRest() {
    var travel = TerminalProgramScroll.Travel()
    #expect(travel.rows(forTravel: 10, rowHeight: 14) == 0)
    #expect(travel.rows(forTravel: 10, rowHeight: 14) == 1)
    #expect(travel.rows(forTravel: 36, rowHeight: 14) == 3)
    // Back the other way: the leftover 0 pt, then two rows up.
    #expect(travel.rows(forTravel: -28, rowHeight: 14) == -2)
    #expect(travel.rows(forTravel: 5, rowHeight: 0) == 0)
  }

  @Test
  func oneUpdateNeverQueuesMoreThanItsCap() {
    var travel = TerminalProgramScroll.Travel()
    #expect(travel.rows(forTravel: 10_000, rowHeight: 14) == TerminalProgramScroll.maxRowsPerUpdate)
  }

  @Test
  func aProgramThatDoesNotTrackTheMouseGetsArrowKeys() {
    #expect(TerminalProgramScroll.events(rows: 2, wheel: nil) == [.press("ArrowUp"), .press("ArrowUp")])
    #expect(TerminalProgramScroll.events(rows: -1, wheel: nil) == [.press("ArrowDown")])
    #expect(TerminalProgramScroll.events(rows: 0, wheel: nil).isEmpty)
  }

  @Test
  func aProgramThatTracksTheMouseGetsOneWheelReportPerRow() {
    let two = TerminalProgramScroll.events(rows: 2, wheel: Self.wheelUp)
    #expect(two == [.text(Self.wheelUp + Self.wheelUp)])
    let down = "\u{1B}[<65;40;12M"
    #expect(TerminalProgramScroll.events(rows: -1, wheel: down) == [.text(down)])
  }

  // MARK: - Following the finger

  /// A follower whose program has answered one report, at rest.
  private func answeredFollower() -> TerminalProgramScroll.Follower {
    var follower = TerminalProgramScroll.Follower()
    #expect(follower.travel(14, rowHeight: 14, now: 0) == 1)
    follower.scrolled(lines: 1, rowHeight: 14, now: 0.02)
    #expect(follower.isAnswered)
    follower.rest()
    return follower
  }

  @Test
  func aProgramThatDoesNotSayHowFarItScrolledIsCountedInRows() {
    var follower = TerminalProgramScroll.Follower()
    #expect(follower.travel(10, rowHeight: 14, now: 0) == 0)
    #expect(follower.travel(10, rowHeight: 14, now: 0.01) == 1)
    #expect(follower.travel(36, rowHeight: 14, now: 0.02) == 3)
    #expect(follower.travel(-28, rowHeight: 14, now: 0.03) == -2)
    // Its screen is never shifted, and lifting asks for nothing more.
    #expect(follower.offset(rowHeight: 14) == 0)
    #expect(follower.release(rowHeight: 14, now: 0.04) == 0)
    #expect(!follower.isAnswered)
  }

  @Test
  func aScrollTheOtherWayOrLateIsNotAnAnswer() {
    var follower = TerminalProgramScroll.Follower()
    #expect(follower.travel(14, rowHeight: 14, now: 0) == 1)
    follower.scrolled(lines: -1, rowHeight: 14, now: 0.02)
    #expect(!follower.isAnswered)
    follower.scrolled(lines: 1, rowHeight: 14, now: 2)
    #expect(!follower.isAnswered)
  }

  @Test
  func theScreenFollowsTheFingerByThePoint() {
    var follower = answeredFollower()
    // Less than a row: nothing is asked, and the screen has moved 5 pt.
    #expect(follower.travel(5, rowHeight: 14, now: 1) == 0)
    #expect(follower.offset(rowHeight: 14) == 5)
    // Past a row: one is asked for, and the screen is 16 pt along.
    #expect(follower.travel(11, rowHeight: 14, now: 1.01) == 1)
    #expect(follower.offset(rowHeight: 14) == 16)
    // The program scrolls the row: the rows moved 14 pt, the shift gives
    // them back, and the screen is still 16 pt from where it started.
    follower.scrolled(lines: 1, rowHeight: 14, now: 1.03)
    #expect(follower.offset(rowHeight: 14) == 2)
    // A row is not asked for twice while its answer is on the way.
    #expect(follower.travel(11, rowHeight: 14, now: 1.04) == 0)
    #expect(follower.travel(2, rowHeight: 14, now: 1.05) == 1)
    #expect(follower.travel(1, rowHeight: 14, now: 1.06) == 0)
  }

  @Test
  func aProgramThatRanAheadIsWaitedFor() {
    var follower = answeredFollower()
    #expect(follower.travel(14, rowHeight: 14, now: 1) == 1)
    // One report, four rows: Claude Code accelerates.
    follower.scrolled(lines: 4, rowHeight: 14, now: 1.02)
    // The rows are 42 pt ahead of the finger. The screen is not shifted
    // back against the finger.
    #expect(follower.offset(rowHeight: 14) == 0)
    // Nothing is asked for, either way, until the finger has caught up
    // and is as far ahead as the shift can show: the next report is
    // expected to scroll four rows again.
    #expect(follower.travel(28, rowHeight: 14, now: 1.03) == 0)
    #expect(follower.travel(14, rowHeight: 14, now: 1.04) == 0)
    #expect(follower.travel(14, rowHeight: 14, now: 1.05) == 0)
    #expect(follower.offset(rowHeight: 14) == 14)
    #expect(follower.travel(14, rowHeight: 14, now: 1.06) == 1)
  }

  @Test
  func theShiftStopsAtItsLimit() {
    var follower = answeredFollower()
    // The end of the transcript: reports scroll nothing.
    for step in 0..<20 { _ = follower.travel(14, rowHeight: 14, now: 1 + Double(step) * 0.01) }
    #expect(follower.offset(rowHeight: 14) == TerminalProgramScroll.Follower.maxOffsetRows * 14)
    // Unanswered reports are taken as done after the wait.
    let expired = follower.expire(now: 3, rowHeight: 14)
    #expect(expired)
    #expect(abs(follower.offset(rowHeight: 14)) <= TerminalProgramScroll.Follower.maxOffsetRows * 14)
    // Turning back is not held up by what the end swallowed.
    #expect(follower.travel(-42, rowHeight: 14, now: 3.01) < 0)
  }

  @Test
  func theEndOfTheTranscriptStopsShiftingTheScreen() {
    var follower = answeredFollower()
    #expect(follower.travel(14, rowHeight: 14, now: 1) == 1)
    #expect(follower.travel(14, rowHeight: 14, now: 1.1) == 1)
    #expect(follower.offset(rowHeight: 14) == 28)
    // No answer in time: the screen goes back, eased.
    #expect(follower.travel(7, rowHeight: 14, now: 1.6) == 0)
    #expect(follower.didJump)
    #expect(follower.offset(rowHeight: 14) == 0)
    // Further that way rows are still asked for, and nothing shifts.
    #expect(follower.travel(7, rowHeight: 14, now: 1.7) == 1)
    #expect(!follower.didJump)
    #expect(follower.offset(rowHeight: 14) == 0)
    #expect(follower.release(rowHeight: 14, now: 1.8) == 0)
    // The program scrolls that way again (new output came): the next
    // swipe shifts as before.
    follower.rest()
    #expect(follower.travel(20, rowHeight: 14, now: 3) == 1)
    #expect(follower.offset(rowHeight: 14) == 20)
  }

  @Test
  func turningBackFromTheEndShiftsAtOnce() {
    var follower = answeredFollower()
    #expect(follower.travel(14, rowHeight: 14, now: 1) == 1)
    #expect(follower.travel(7, rowHeight: 14, now: 1.6) == 0)
    #expect(follower.travel(-5, rowHeight: 14, now: 1.7) == 0)
    #expect(follower.offset(rowHeight: 14) == -5)
  }

  @Test
  func aProgramThatScrollsSeveralRowsAReportIsAskedLessOften() {
    var follower = answeredFollower()
    var asked = 0
    var scrolled = 0
    // The finger moves two rows every 16 ms; the program scrolls four rows
    // for every report, 20 ms after it is asked.
    var due: [(time: Double, rows: Int)] = []
    for step in 0..<60 {
      let now = 1 + Double(step) * 0.016
      while let first = due.first, first.time <= now {
        follower.scrolled(lines: first.rows * 4, rowHeight: 14, now: first.time)
        scrolled += first.rows * 4
        due.removeFirst()
      }
      let rows = follower.travel(28, rowHeight: 14, now: now)
      if rows != 0 { due.append((now + 0.02, rows)) }
      asked += rows
    }
    // 120 rows of travel: about a quarter as many reports, and the
    // program ends within a few rows of the finger.
    #expect(asked < 45)
    #expect(abs(scrolled - 120) <= 12)
  }

  @Test
  func liftingAsksForTheRowTheFingerWasHeadingFor() {
    var follower = answeredFollower()
    #expect(follower.travel(10, rowHeight: 14, now: 1) == 0)
    #expect(follower.release(rowHeight: 14, now: 1.01) == 1)
    follower.scrolled(lines: 1, rowHeight: 14, now: 1.03)
    #expect(follower.offset(rowHeight: 14) == -4)
    follower.rest()
    #expect(follower.offset(rowHeight: 14) == 0)

    #expect(follower.travel(5, rowHeight: 14, now: 2) == 0)
    #expect(follower.release(rowHeight: 14, now: 2.01) == 1)
    follower.scrolled(lines: 1, rowHeight: 14, now: 2.03)
    follower.rest()

    // Too little to ask a row for.
    #expect(follower.travel(-1, rowHeight: 14, now: 3) == 0)
    #expect(follower.release(rowHeight: 14, now: 3.01) == 0)
  }

  @Test
  func liftingOverAProgramThatRanAheadMovesNothingBack() {
    var follower = answeredFollower()
    #expect(follower.travel(14, rowHeight: 14, now: 1) == 1)
    follower.scrolled(lines: 3, rowHeight: 14, now: 1.02)
    // Two rows ahead of the finger: not shown while it is down, and
    // neither shown nor taken back once it lifts.
    #expect(follower.offset(rowHeight: 14) == 0)
    #expect(follower.release(rowHeight: 14, now: 1.03) == 0)
    #expect(follower.offset(rowHeight: 14) == 0)
    #expect(!follower.isWaitingForAnswer)
  }

  @Test
  func travelStillOwedAfterLiftingIsAskedForOnceMore() {
    var follower = answeredFollower()
    #expect(follower.travel(40, rowHeight: 14, now: 1) == 2)
    follower.scrolled(lines: 1, rowHeight: 14, now: 1.02)
    #expect(follower.release(rowHeight: 14, now: 1.03) == 1)
    // Neither report left is answered: 26 pt are still owed.
    #expect(follower.insist(rowHeight: 14, now: 1.3) == 2)
    follower.scrolled(lines: 2, rowHeight: 14, now: 1.32)
    #expect(follower.offset(rowHeight: 14) == -2)
    #expect(follower.insist(rowHeight: 14, now: 1.6) == 0)
  }

  @Test
  func scrolledLinesAreReadFromTheProgramsOutput() {
    func lines(_ text: String) -> Int { TerminalProgramScroll.Follower.scrolledLines(in: Array(text.utf8)) }
    // Claude Code's redraw: a synchronized update that scrolls a region.
    #expect(lines("\u{1B}[?2026h\u{1B}[2;28r\u{1B}[1T\u{1B}[2;1Hline\u{1B}[r\u{1B}[?2026l") == 1)
    #expect(lines("\u{1B}[3S") == -3)
    #expect(lines("\u{1B}[T\u{1B}[2T") == 3)
    // Not scrolls: text, other sequences, and a mouse tracking `T` with
    // several parameters.
    #expect(lines("3T 2S\u{1B}[2;28r\u{1B}[1;2;3;4;5T\u{1B}[?2026l") == 0)
  }

  @Test
  func theRegionAndAScreenSwitchAreReadFromTheProgramsOutput() {
    func read(_ text: String) -> TerminalProgramScroll.Follower.Output {
      TerminalProgramScroll.Follower.read(Array(text.utf8))
    }
    #expect(read("\u{1B}[2;28r\u{1B}[1T").region == 2...28)
    // A reset region (`CSI r`) keeps the last one set.
    #expect(read("\u{1B}[r").region == nil)
    #expect(!read("\u{1B}[?2026h\u{1B}[?25l").switchesScreen)
    #expect(read("\u{1B}[?1049l").switchesScreen)
    #expect(read("\u{1B}[?1049h\u{1B}[?1000h").switchesScreen)
  }

  @Test
  func waitingRowsAreOneNetCount() {
    let down = "\u{1B}[<65;40;12M"
    var pending = TerminalProgramScroll.Pending()
    #expect(pending.take() == nil)
    pending.add(rows: 3, wheel: Self.wheelUp)
    pending.add(rows: -1, wheel: down)
    #expect(pending.take() == Self.wheelUp + Self.wheelUp)
    #expect(pending.take() == nil)
    // Back and forth to where it started: nothing to send.
    pending.add(rows: 2, wheel: Self.wheelUp)
    pending.add(rows: -2, wheel: down)
    #expect(pending.take() == nil)
    pending.add(rows: -1, wheel: down)
    #expect(pending.take() == down)
  }

  @Test
  func aStalledConnectionKeepsOnlySoManyRowsWaiting() {
    var pending = TerminalProgramScroll.Pending()
    for _ in 0..<100 { pending.add(rows: 24, wheel: "w") }
    #expect(pending.take()?.count == TerminalProgramScroll.Pending.maxRows)
  }

  private func seatStore(
    clock: TestClock<Duration>, typeBytes: @escaping @Sendable (String, Data) async throws -> Void
  ) -> TestStoreOf<TerminalStreamFeature> {
    var initial = TerminalStreamFeature.State(
      paneID: "A", permission: .interactive, isConnected: true, screen: TerminalScreenModel(isRecording: true))
    initial.phase = .live
    initial.grid = .init(cols: 80, rows: 24)
    initial.isAttached = true
    initial.supportsSeats = true
    initial.seat = .init(cols: 80, rows: 24)
    let store = TestStore(initialState: initial) {
      TerminalStreamFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.remoteClient.typeBytes = typeBytes
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  @Test
  func aSwipeIsTypedAtItsOwnPaceNotTheConnections() async {
    let down = "\u{1B}[<65;40;12M"
    let clock = TestClock()
    let typed = LockIsolated<[Data]>([])
    // A Mac that never answers: a slow connection at its worst.
    let store = seatStore(clock: clock) { _, bytes in
      typed.withValue { $0.append(bytes) }
      try await Task.never()
    }

    // The first row leaves at once.
    await store.send(.programScrolled(rows: 1, wheel: Self.wheelUp))
    for _ in 0..<100 where typed.value.isEmpty { await Task.yield() }
    #expect(typed.value == [Data(Self.wheelUp.utf8)])
    #expect(store.state.outbox.isEmpty)

    // Rows within the same frame wait for the next, as one net count.
    await store.send(.programScrolled(rows: 2, wheel: Self.wheelUp))
    await store.send(.programScrolled(rows: -1, wheel: down))
    #expect(typed.value.count == 1)

    // The next frame sends them, though the first call is unanswered.
    await clock.advance(by: TerminalStreamFeature.programScrollPace)
    await store.receive(\.programScrollPaceElapsed)
    for _ in 0..<100 where typed.value.count < 2 { await Task.yield() }
    #expect(typed.value == [Data(Self.wheelUp.utf8), Data(Self.wheelUp.utf8)])
    await store.skipInFlightEffects()
  }

  @Test
  func aStalledConnectionHoldsBackTheSwipe() async {
    let clock = TestClock()
    let calls = LockIsolated(0)
    let store = seatStore(clock: clock) { _, _ in
      calls.withValue { $0 += 1 }
      try await Task.never()
    }
    for _ in 0..<TerminalStreamFeature.maxProgramScrollsInFlight {
      await store.send(.programScrolled(rows: 1, wheel: Self.wheelUp))
      await clock.advance(by: TerminalStreamFeature.programScrollPace)
      await store.receive(\.programScrollPaceElapsed)
    }
    // Every call allowed is out and unanswered: the rest wait.
    for _ in 0..<3 { await store.send(.programScrolled(rows: 1, wheel: Self.wheelUp)) }
    for _ in 0..<100 { await Task.yield() }
    #expect(calls.value == TerminalStreamFeature.maxProgramScrollsInFlight)
    #expect(store.state.programScroll.rows == 3)
    await store.skipInFlightEffects()
  }

  @Test
  func aMacWithoutASeatTurnsTheNextSwipeIntoArrowKeys() async {
    let clock = TestClock()
    let store = seatStore(clock: clock) { _, _ in throw RemoteFailure(.unsupported, "no terminal seat") }
    await store.send(.programScrolled(rows: 1, wheel: Self.wheelUp))
    await store.receive(\.programScrollSent)
    #expect(store.state.isSeatUnavailable)
    await store.send(.programScrolled(rows: 2, wheel: Self.wheelUp))
    #expect(store.state.outbox == Array(repeating: .press("ArrowUp"), count: 2))
    await store.skipInFlightEffects()
  }

  @Test
  func wheelReportsAreTypedOnlyThroughASeat() async {
    let clock = TestClock()
    var initial = TerminalStreamFeature.State(
      paneID: "A", permission: .interactive, isConnected: true, screen: TerminalScreenModel(isRecording: true))
    initial.phase = .live
    initial.grid = .init(cols: 80, rows: 24)
    initial.isAttached = true
    let store = TestStore(initialState: initial) {
      TerminalStreamFeature()
    } withDependencies: {
      $0.continuousClock = clock
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    // No seat: keys go through the Mac's surface, which strips escapes.
    await store.send(.programScrolled(rows: 3, wheel: Self.wheelUp))
    #expect(store.state.outbox == Array(repeating: .press("ArrowUp"), count: 3))
  }

  @Test
  func readOnlyDevicesScrollNothing() async {
    let initial = TerminalStreamFeature.State(
      paneID: "A", permission: .readOnly, isConnected: true, screen: TerminalScreenModel(isRecording: true))
    let store = TestStore(initialState: initial) { TerminalStreamFeature() }
    await store.send(.programScrolled(rows: 3, wheel: nil))
  }
}
