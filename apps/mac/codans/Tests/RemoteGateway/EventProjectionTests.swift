import Foundation
import Testing

@testable import Codans
@testable import CodansCore
@testable import CodansIPC

/// The phase 2 summary fields: split layout, zoom, working directory,
/// liveness and the Mac's active pane.
@MainActor
struct EventProjectionTests {
  private let pane1 = Pane(workingDirectory: "/repo")
  private let pane2 = Pane(workingDirectory: "/repo/sub")
  private let pane3 = Pane(workingDirectory: "/repo")

  private func catalog() throws -> Catalog {
    let tree = try SplitTree(leaf: pane1.id)
      .inserting(pane2.id, at: pane1.id, direction: .right)
      .inserting(pane3.id, at: pane2.id, direction: .down)
    let tab = Tab(splitTree: SplitTree(root: tree.root, zoomed: pane3.id), panes: [pane1, pane2, pane3])
    let worktree = Worktree(name: "main", path: "/repo", branch: "main", tabs: [tab])
    return Catalog(projects: [Project(name: "repo", rootPath: "/repo", worktrees: [worktree])])
  }

  private func summary(
    liveDirectory: (PaneID) -> String? = { _ in nil },
    paneIsLive: ((PaneID) -> Bool)? = nil,
    activePaneID: PaneID? = nil
  ) throws -> IPC.HierarchySummary {
    EventProjection.hierarchySummary(
      catalog: try catalog(),
      handles: IPC.TargetHandles(tabs: [:], panes: [:]),
      focusedPane: { _ in nil },
      paneTitle: { _ in nil },
      activePaneID: activePaneID,
      liveDirectory: liveDirectory,
      paneIsLive: paneIsLive)
  }

  @Test
  func tabCarriesItsSplitTreeAndZoomedPane() throws {
    let tab = try #require(try summary().projects.first?.worktrees.first?.tabs.first)
    #expect(
      tab.layout
        == .split(
          direction: .horizontal, ratio: 0.5,
          left: .leaf(paneID: pane1.id.description),
          right: .split(
            direction: .vertical, ratio: 0.5,
            left: .leaf(paneID: pane2.id.description),
            right: .leaf(paneID: pane3.id.description))))
    #expect(tab.layout?.paneIDs == [pane1, pane2, pane3].map(\.id.description))
    #expect(tab.zoomedPaneID == pane3.id.description)
  }

  @Test
  func paneReportsLiveDirectoryAndLiveness() throws {
    let live = pane2.id
    let result = try summary(
      liveDirectory: { $0 == live ? "/tmp/elsewhere" : nil },
      paneIsLive: { $0 == live },
      activePaneID: live)
    let panes = try #require(result.projects.first?.worktrees.first?.tabs.first?.panes)
    #expect(panes.map(\.cwd) == ["/repo", "/tmp/elsewhere", "/repo"])
    #expect(panes.map(\.isLive) == [false, true, false])
    #expect(result.activePaneID == live.description)
  }

  @Test
  func livenessIsOmittedWithoutARuntime() throws {
    let panes = try #require(try summary().projects.first?.worktrees.first?.tabs.first?.panes)
    #expect(panes.allSatisfy { $0.isLive == nil })
  }

  // MARK: - Sidebar row fields

  private func rowSummary(
    _ project: Project,
    changes: (WorktreeID) -> LocalDiffStats? = { _ in nil },
    pullRequest: (WorktreeID) -> PullRequestSnapshot? = { _ in nil },
    hasUnread: (WorktreeID) -> Bool = { _ in false }
  ) throws -> IPC.ProjectSummary {
    let summary = EventProjection.hierarchySummary(
      catalog: Catalog(projects: [project]),
      handles: IPC.TargetHandles(tabs: [:], panes: [:]),
      focusedPane: { _ in nil },
      paneTitle: { _ in nil },
      changes: changes,
      pullRequest: pullRequest,
      hasUnread: hasUnread)
    return try #require(summary.projects.first)
  }

  @Test
  func gitProjectMarksItsMainCheckoutAndHasNoRowWorktree() throws {
    let main = Worktree(name: "main", path: "/repo", branch: "main")
    let feature = Worktree(name: "feature", path: "/trees/feature", branch: "feature")
    let project = try rowSummary(
      Project(name: "repo", rootPath: "/repo", gitRoot: "/repo", worktrees: [feature, main]))
    #expect(project.worktrees.map(\.isMain) == [false, true])
    #expect(project.rowWorktreeID == nil)
    #expect(project.isWorkspace == false)
  }

  @Test
  func projectCarriesItsSymbolAndColor() throws {
    let project = try rowSummary(
      Project(name: "repo", rootPath: "/repo", color: .red, icon: .symbol("hammer")))
    #expect(project.iconSymbol == "hammer")
    #expect(project.colorHex == "#DF6055")
  }

  @Test
  func customArtworkAndNoColorSendNothing() throws {
    let project = try rowSummary(
      Project(name: "repo", rootPath: "/repo", icon: .custom(fileName: "A1.svg")))
    #expect(project.iconSymbol == nil)
    #expect(project.colorHex == nil)
  }

  @Test
  func folderProjectRowStandsForItsWorktree() throws {
    let root = Worktree(name: "notes", path: "/notes")
    let project = try rowSummary(Project(name: "notes", rootPath: "/notes", worktrees: [root]))
    #expect(project.rowWorktreeID == root.id.description)
    #expect(project.worktrees.map(\.isMain) == [false])
  }

  @Test
  func worktreeCarriesChangesPullRequestAndUnread() throws {
    let dirty = Worktree(name: "dirty", path: "/trees/dirty", branch: "dirty")
    let clean = Worktree(name: "clean", path: "/trees/clean", branch: "clean")
    let snapshot = PullRequestSnapshot(
      number: 42, title: "Fix", state: .open, isDraft: true, headRefName: "dirty", author: "a",
      additions: 1, deletions: 0, commitCount: 1,
      url: try #require(URL(string: "https://example.com/pr/42")), updatedAt: Date(timeIntervalSince1970: 0))
    let project = try rowSummary(
      Project(name: "repo", rootPath: "/repo", gitRoot: "/repo", worktrees: [dirty, clean]),
      changes: { $0 == dirty.id ? LocalDiffStats(additions: 3, deletions: 1) : LocalDiffStats(additions: 0, deletions: 0) },
      pullRequest: { $0 == dirty.id ? snapshot : nil },
      hasUnread: { $0 == dirty.id })
    #expect(project.worktrees[0].changes == IPC.ChangeSummary(additions: 3, deletions: 1))
    #expect(project.worktrees[0].pullRequest == IPC.PullRequestSummary(number: 42, state: "open", isDraft: true))
    #expect(project.worktrees[0].hasUnread == true)
    // Nothing to show is left out, like the sidebar's chip.
    #expect(project.worktrees[1].changes == nil)
    #expect(project.worktrees[1].pullRequest == nil)
    #expect(project.worktrees[1].hasUnread == false)
  }
}
