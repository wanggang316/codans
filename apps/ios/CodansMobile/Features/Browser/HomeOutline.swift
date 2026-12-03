import CodansIPC
import Foundation

/// The home list's category filter: the Mac sidebar's own set.
nonisolated enum HomeFilter: String, CaseIterable, Equatable {
  case all
  case remote
  case workspace
  case unread
  case pullRequests

  var title: String {
    switch self {
    case .all: return "All"
    case .remote: return "Remote"
    case .workspace: return "Workspace"
    case .unread: return "Unread"
    case .pullRequests: return "PR"
    }
  }

  var symbol: String {
    switch self {
    case .all: return "square.grid.2x2.fill"
    case .remote: return ProjectMark.remoteSymbol
    case .workspace: return "square.stack.3d.up.fill"
    case .unread: return "bell.fill"
    case .pullRequests: return "arrow.triangle.pull"
    }
  }

  /// A filter that lists matching worktrees, not whole projects. Its rows
  /// are a subset, so a collapsed project still shows them.
  var matchesWorktrees: Bool { self == .unread || self == .pullRequests }
}

/// One project of the home list with the rows under it.
nonisolated struct HomeSection: Equatable, Identifiable {
  let project: IPC.ProjectSummary
  /// The worktree the project's own row opens: a folder has no repository,
  /// so its row is its only terminal.
  let rowWorktree: IPC.WorktreeSummary?
  /// The rows under the project, in the Mac sidebar's order.
  let worktrees: [IPC.WorktreeSummary]

  var id: String { project.id }

  /// Every worktree of the section, its own row included.
  var allWorktrees: [IPC.WorktreeSummary] { (rowWorktree.map { [$0] } ?? []) + worktrees }
}

/// Maps the Mac's hierarchy to the home list: the Mac sidebar's row order,
/// category filter and a search over names. Pure, so it is tested without a
/// view.
nonisolated enum HomeOutline {
  static func sections(
    projects: [IPC.ProjectSummary], filter: HomeFilter = .all, query: String = ""
  ) -> [HomeSection] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    return projects.compactMap { project in
      guard var section = section(project, filter: filter) else { return nil }
      guard !needle.isEmpty, !project.name.localizedCaseInsensitiveContains(needle) else { return section }
      // The project's name does not match: keep only the rows that do.
      let matches: (IPC.WorktreeSummary) -> Bool = {
        $0.name.localizedCaseInsensitiveContains(needle) || $0.branch?.localizedCaseInsensitiveContains(needle) == true
      }
      section = HomeSection(
        project: project, rowWorktree: section.rowWorktree.flatMap { matches($0) ? $0 : nil },
        worktrees: section.worktrees.filter(matches))
      return section.allWorktrees.isEmpty ? nil : section
    }
  }

  /// The filters worth offering: `all`, and each other one that would list
  /// something. The selected one stays, so it can be switched off after its
  /// last match went away.
  static func offeredFilters(projects: [IPC.ProjectSummary], selected: HomeFilter) -> [HomeFilter] {
    HomeFilter.allCases.filter { filter in
      filter == .all || filter == selected || projects.contains { section($0, filter: filter) != nil }
    }
  }

  private static func section(_ project: IPC.ProjectSummary, filter: HomeFilter) -> HomeSection? {
    let matches: (IPC.WorktreeSummary) -> Bool
    switch filter {
    case .all: matches = { _ in true }
    case .remote:
      guard project.isRemote else { return nil }
      matches = { _ in true }
    case .workspace:
      guard project.isWorkspace == true else { return nil }
      matches = { _ in true }
    case .unread: matches = { $0.hasUnread == true }
    case .pullRequests: matches = { $0.pullRequest != nil }
    }
    let rowWorktree = project.worktrees.first { $0.id == project.rowWorktreeID }
    let children = ordered(project.worktrees.filter { $0.id != rowWorktree?.id }, in: project).filter(matches)
    let section = HomeSection(
      project: project, rowWorktree: rowWorktree.flatMap { matches($0) ? $0 : nil }, worktrees: children)
    return filter.matchesWorktrees && section.allWorktrees.isEmpty ? nil : section
  }

  /// Main checkout, pinned rows, then the rest, each in the Mac's own
  /// order. A Workspace keeps the Mac's order: its rows belong to groups.
  private static func ordered(
    _ worktrees: [IPC.WorktreeSummary], in project: IPC.ProjectSummary
  ) -> [IPC.WorktreeSummary] {
    guard project.isWorkspace != true else { return worktrees }
    let main = worktrees.filter { $0.isMain == true }
    let pinned = worktrees.filter { $0.isPinned && $0.isMain != true }
    let rest = worktrees.filter { !$0.isPinned && $0.isMain != true }
    return main + pinned + rest
  }
}

/// The projects folded shut on this device, kept across launches. The Mac's
/// own sidebar folds on its own: a phone looks at other things.
nonisolated struct CollapsedProjects: RawRepresentable, Equatable {
  var ids: Set<String> = []

  init() {}

  init?(rawValue: String) {
    ids = Set(rawValue.split(separator: ",").map(String.init))
  }

  var rawValue: String { ids.sorted().joined(separator: ",") }

  func contains(_ id: String) -> Bool { ids.contains(id) }

  mutating func toggle(_ id: String) {
    if ids.remove(id) == nil { ids.insert(id) }
  }
}
