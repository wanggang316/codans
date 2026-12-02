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
