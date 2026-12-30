import CodansIPC
import Testing

@testable import CodansMobile

/// The terminal header's second line: the agent on screen, else the
/// worktree's most urgent agents, else where the worktree lives.
@MainActor
struct WorktreeTitleTests {
  private func location(branch: String? = "main") -> PaneLocation {
    let pane = IPC.PaneSummary(id: "A", handle: "p1", title: "claude", agent: "claude", labels: [])
    let tab = IPC.TabSummary(id: "T", handle: "t1", title: "shell", focusedPaneID: "A", panes: [pane])
    let worktree = IPC.WorktreeSummary(
      id: "W", name: "main", branch: branch, isPinned: false, selectedTabID: "T", tabs: [tab])
    let project = IPC.ProjectSummary(
      id: "P", name: "codans", isRemote: false, selectedWorktreeID: "W", worktrees: [worktree])
    return PaneLocation(project: project, worktree: worktree, tab: tab, pane: pane)
  }

  private func agents(_ entries: [IPC.AgentStateEntry]) -> AgentsFeature.State {
    var state = AgentsFeature.State()
    for entry in entries { state.entries[entry.paneID] = entry }
    return state
  }

  @Test
  func theAgentOnScreenIsNamedWithItsState() {
    let status = WorktreeTitle.status(for: location(), agents: agents([Fixtures.agent("A", state: "working")]))
    #expect(status == WorktreeTitle.Status(kind: .working, text: "Claude Code · Working"))
  }

  @Test
  func anAgentWaitingElsewhereInTheWorktreeShowsFromAShell() {
    let waiting = agents([Fixtures.agent("B", state: "blocked"), Fixtures.agent("C", state: "blocked")])
    let status = WorktreeTitle.status(for: location(), agents: waiting)
    #expect(status == WorktreeTitle.Status(kind: .needsInput, text: "Needs input · 2"))
  }

  @Test
  func idleAgentsElsewhereSayNothing() {
    #expect(WorktreeTitle.status(for: location(), agents: agents([Fixtures.agent("B", state: "idle")])) == nil)
    #expect(WorktreeTitle.status(for: location(), agents: agents([])) == nil)
  }

  @Test
  func theBranchShowsOnlyWhenItAddsToTheName() {
    #expect(WorktreeTitle.context(for: location(), hasStatus: false) == "codans")
    #expect(WorktreeTitle.context(for: location(branch: "feat/header"), hasStatus: false) == "codans · feat/header")
    #expect(WorktreeTitle.context(for: location(branch: nil), hasStatus: false) == "codans")
    // Beside an agent's state only the project fits.
    #expect(WorktreeTitle.context(for: location(branch: "feat/header"), hasStatus: true) == "codans")
  }
}
