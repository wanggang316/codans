import CodansIPC
import Testing

@testable import CodansMobile

/// The home list's order, filters and search.
struct HomeOutlineTests {
  private func worktree(
    _ id: String, branch: String? = nil, isPinned: Bool = false, isMain: Bool? = false,
    pullRequest: IPC.PullRequestSummary? = nil, hasUnread: Bool? = false
  ) -> IPC.WorktreeSummary {
    IPC.WorktreeSummary(
      id: id, name: id, branch: branch ?? id, isPinned: isPinned, selectedTabID: nil, tabs: [],
      isMain: isMain, pullRequest: pullRequest, hasUnread: hasUnread)
  }

  private func project(
    _ id: String, isRemote: Bool = false, worktrees: [IPC.WorktreeSummary], rowWorktreeID: String? = nil,
    isWorkspace: Bool? = false
  ) -> IPC.ProjectSummary {
    IPC.ProjectSummary(
      id: id, name: id, isRemote: isRemote, selectedWorktreeID: nil, worktrees: worktrees,
      rowWorktreeID: rowWorktreeID, isWorkspace: isWorkspace)
  }

  @Test
  func worktreesListMainThenPinnedThenTheRest() {
    let repo = project(
      "repo",
      worktrees: [
        worktree("b"), worktree("pinned", isPinned: true), worktree("a"), worktree("main", isMain: true),
      ])
    let sections = HomeOutline.sections(projects: [repo])
    #expect(sections.map(\.worktrees).first?.map(\.id) == ["main", "pinned", "b", "a"])
  }

  @Test
  func anOlderMacWithoutMainMarkersStillListsPinnedFirst() {
    let repo = project(
      "repo", worktrees: [worktree("a", isMain: nil), worktree("pinned", isPinned: true, isMain: nil)],
      isWorkspace: nil)
    #expect(HomeOutline.sections(projects: [repo]).first?.worktrees.map(\.id) == ["pinned", "a"])
  }

  @Test
  func aWorkspaceKeepsTheMacsOrder() {
    let workspace = project(
      "ws", worktrees: [worktree("b"), worktree("a", isPinned: true)], isWorkspace: true)
    #expect(HomeOutline.sections(projects: [workspace]).first?.worktrees.map(\.id) == ["b", "a"])
  }

  @Test
  func aFolderProjectsRowStandsForItsWorktree() {
    let notes = project("notes", worktrees: [worktree("root"), worktree("extra")], rowWorktreeID: "root")
    let section = HomeOutline.sections(projects: [notes]).first
    #expect(section?.rowWorktree?.id == "root")
    #expect(section?.worktrees.map(\.id) == ["extra"])
  }

  @Test
  func categoryFiltersKeepWholeProjects() {
    let local = project("local", worktrees: [worktree("a")])
    let remote = project("remote", isRemote: true, worktrees: [worktree("b")])
    let workspace = project("ws", worktrees: [worktree("c")], isWorkspace: true)
    let projects = [local, remote, workspace]
    #expect(HomeOutline.sections(projects: projects, filter: .remote).map(\.id) == ["remote"])
    #expect(HomeOutline.sections(projects: projects, filter: .workspace).map(\.id) == ["ws"])
  }

  @Test
  func liveFiltersListOnlyMatchingWorktreesAndDropEmptyProjects() {
    let pullRequest = IPC.PullRequestSummary(number: 7, state: "open", isDraft: false)
    let repo = project(
      "repo", worktrees: [worktree("a", pullRequest: pullRequest), worktree("b", hasUnread: true), worktree("c")])
    let quiet = project("quiet", worktrees: [worktree("d")])
    let unread = HomeOutline.sections(projects: [repo, quiet], filter: .unread)
    #expect(unread.map(\.id) == ["repo"])
    #expect(unread.first?.worktrees.map(\.id) == ["b"])
    let pullRequests = HomeOutline.sections(projects: [repo, quiet], filter: .pullRequests)
    #expect(pullRequests.first?.worktrees.map(\.id) == ["a"])
  }

  @Test
  func searchMatchesWorktreeNamesAndBranchesOrTheWholeProject() {
    let repo = project("codans", worktrees: [worktree("ios", branch: "feat/ios-home"), worktree("main")])
    let other = project("notes", worktrees: [worktree("draft")])
    let byBranch = HomeOutline.sections(projects: [repo, other], query: "HOME")
    #expect(byBranch.map(\.id) == ["codans"])
    #expect(byBranch.first?.worktrees.map(\.id) == ["ios"])
    // A project that matches by name keeps every row.
    let byProject = HomeOutline.sections(projects: [repo, other], query: " coda ")
    #expect(byProject.first?.worktrees.map(\.id) == ["ios", "main"])
    #expect(HomeOutline.sections(projects: [repo, other], query: "zzz").isEmpty)
  }

  @Test
  func onlyFiltersThatListSomethingAreOffered() {
    let pullRequest = IPC.PullRequestSummary(number: 7, state: "open", isDraft: false)
    let repo = project("repo", worktrees: [worktree("a", pullRequest: pullRequest)])
    #expect(HomeOutline.offeredFilters(projects: [repo], selected: .all) == [.all, .pullRequests])
    // The selected filter stays so it can be switched off.
    #expect(HomeOutline.offeredFilters(projects: [repo], selected: .unread) == [.all, .unread, .pullRequests])
  }

  @Test
  func collapsedProjectsRoundTripThroughStorage() {
    var collapsed = CollapsedProjects()
    collapsed.toggle("B")
    collapsed.toggle("A")
    #expect(collapsed.rawValue == "A,B")
    #expect(CollapsedProjects(rawValue: "A,B") == collapsed)
    collapsed.toggle("A")
    #expect(!collapsed.contains("A"))
    #expect(CollapsedProjects(rawValue: "")?.ids.isEmpty == true)
  }

  @MainActor
  @Test
  func quietAgentsPillCountsEveryAgent() {
    #expect(AgentsPill.Counts(working: 0, blocked: 0, total: 0).quietTitle == "No agents")
    #expect(AgentsPill.Counts(working: 0, blocked: 0, total: 1).quietTitle == "1 agent")
    #expect(AgentsPill.Counts(working: 0, blocked: 0, total: 3).quietTitle == "3 agents")
  }
}
