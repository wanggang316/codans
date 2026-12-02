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
    var carry = 2
    let up = TerminalProgramScroll.events(rows: 2, wheel: nil, carry: &carry)
    #expect(up == [.press("ArrowUp"), .press("ArrowUp")])
    #expect(carry == 0)
    #expect(TerminalProgramScroll.events(rows: -1, wheel: nil, carry: &carry) == [.press("ArrowDown")])
    #expect(TerminalProgramScroll.events(rows: 0, wheel: nil, carry: &carry).isEmpty)
  }

  @Test
  func aProgramThatTracksTheMouseGetsOneWheelNotchPerThreeRows() {
    var carry = 0
    #expect(TerminalProgramScroll.events(rows: 2, wheel: Self.wheelUp, carry: &carry).isEmpty)
    #expect(carry == 2)
    let notches = TerminalProgramScroll.events(rows: 5, wheel: Self.wheelUp, carry: &carry)
    #expect(notches == [.text(Self.wheelUp + Self.wheelUp)])
    #expect(carry == 1)
    // Turning around drops the row left over from the other direction.
    let down = "\u{1B}[<65;40;12M"
    #expect(TerminalProgramScroll.events(rows: -3, wheel: down, carry: &carry) == [.text(down)])
    #expect(carry == 0)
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
