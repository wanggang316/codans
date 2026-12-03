import ComposableArchitecture
import Testing

@testable import CodansMobile

/// Opening a first terminal in a worktree that has none.
@MainActor
struct BrowserFeatureTests {
  @Test
  func newTerminalOpensATabAtTheWorktreeRootAndReportsItsPane() async {
    let asked = LockIsolated<[PaneLocator]>([])
    let store = TestStore(initialState: BrowserFeature.State()) {
      BrowserFeature()
    } withDependencies: {
      $0.remoteClient.createTab = { location, workingDirectory in
        #expect(workingDirectory == nil)
        asked.withValue { $0.append(location) }
        return "PANE"
      }
    }

    await store.send(.newTerminalTapped(projectID: "P", worktreeID: "W")) {
      $0.openingTerminalInWorktree = "W"
    }
    await store.receive(\.newTerminalFinished) {
      $0.openingTerminalInWorktree = nil
      $0.openedTerminal = .init(worktreeID: "W", paneID: "PANE")
    }
    #expect(asked.value == [PaneLocator(projectID: "P", worktreeID: "W", tabID: "", paneID: "")])

    await store.send(.openedTerminalHandled) {
      $0.openedTerminal = nil
    }
  }

  @Test
  func aTapWhileOneIsOpeningOpensNothingMore() async {
    var initial = BrowserFeature.State()
    initial.openingTerminalInWorktree = "W"
    // `createTab` is unimplemented here: calling it would fail the test.
    let store = TestStore(initialState: initial) { BrowserFeature() }
    await store.send(.newTerminalTapped(projectID: "P", worktreeID: "W"))
  }

  @Test
  func aRefusedTerminalSaysWhyAndCanBeTriedAgain() async {
    let store = TestStore(initialState: BrowserFeature.State()) {
      BrowserFeature()
    } withDependencies: {
      $0.remoteClient.createTab = { _, _ in throw RemoteFailure(.forbidden, "This device is view only.") }
    }

    await store.send(.newTerminalTapped(projectID: "P", worktreeID: "W")) {
      $0.openingTerminalInWorktree = "W"
    }
    await store.receive(\.newTerminalFinished) {
      $0.openingTerminalInWorktree = nil
      $0.openTerminalFailure = .init(worktreeID: "W", message: "This device is view only.")
    }
    await store.send(.newTerminalTapped(projectID: "P", worktreeID: "W")) {
      $0.openingTerminalInWorktree = "W"
      $0.openTerminalFailure = nil
    }
    await store.receive(\.newTerminalFinished) {
      $0.openingTerminalInWorktree = nil
      $0.openTerminalFailure = .init(worktreeID: "W", message: "This device is view only.")
    }
  }

  @Test
  func pinAndRenameAskTheMacAndLeaveTheTreeToItsEvent() async {
    let asked = LockIsolated<[String]>([])
    let store = TestStore(initialState: BrowserFeature.State()) {
      BrowserFeature()
    } withDependencies: {
      $0.remoteClient.setWorktreePinned = { project, worktree, pinned in
        asked.withValue { $0.append("pin \(project) \(worktree) \(pinned)") }
      }
      $0.remoteClient.renameWorktree = { project, worktree, name in
        asked.withValue { $0.append("rename \(project) \(worktree) \(name)") }
      }
    }

    await store.send(.worktreePinSet(projectID: "P", worktreeID: "W", pinned: true))
    await store.send(.worktreeRenamed(projectID: "P", worktreeID: "W", name: "  Hotfix "))
    await store.finish()
    #expect(asked.value == ["pin P W true", "rename P W Hotfix"])
  }

  @Test
  func aBlankNameAsksNothing() async {
    // `renameWorktree` is unimplemented here: calling it would fail the test.
    let store = TestStore(initialState: BrowserFeature.State()) { BrowserFeature() }
    await store.send(.worktreeRenamed(projectID: "P", worktreeID: "W", name: "   "))
  }

  @Test
  func aRefusedRowChangeSaysWhy() async {
    let store = TestStore(initialState: BrowserFeature.State()) {
      BrowserFeature()
    } withDependencies: {
      $0.remoteClient.setWorktreePinned = { _, _, _ in
        throw RemoteFailure(.forbidden, "This device is view only.")
      }
    }

    await store.send(.worktreePinSet(projectID: "P", worktreeID: "W", pinned: true))
    await store.receive(\.rowActionFailed) {
      $0.rowActionFailure = "This device is view only."
    }
    await store.send(.rowActionFailureDismissed) {
      $0.rowActionFailure = nil
    }
  }
}
