import CodansCore
import CodansIPC
import Foundation

/// The branches of one repository, as the New Worktree form loads them.
struct WorktreeBranches: Equatable, Sendable {
  /// Local branches and remote-tracking refs, in git's order.
  var refs: [String] = []
  var localBranches: [String] = []
  /// `origin/<default branch>`, when the repository has one.
  var defaultRemoteRef: String?
}

/// `hierarchy.worktreeOptions`: the New Worktree form's choices and
/// defaults for a project, read-only. A paired phone shows them on its New
/// Agent page; the values a caller then sends to `hierarchy.createWorktree`
/// are checked there, not here.
extension HierarchyHandlers {
  public func worktreeOptions(_ params: JSONValue) async -> RouterOutcome {
    await Task.yield()
    guard let req = try? params.decoded(as: IPC.DescribeRequest.self) else {
      return .failed(.invalidParams(message: "worktreeOptions requires {id}", path: nil))
    }
    guard let project = manager.catalog.projects.first(where: { $0.id.raw == req.id }) else {
      return .failed(.notFound(kind: "project", id: req.id.uuidString))
    }
    let settings = settingsProvider()
    let projectGit = settings.projects[project.id]?.git
    // Only a git project on this Mac has a form: `createWorktree` keeps a
    // remote or folder project catalog-only.
    var branches = WorktreeBranches()
    if let worktreeBranches, !project.isRemote, !project.isWorkspace, let gitRoot = project.gitRoot {
      branches = await worktreeBranches(URL(fileURLWithPath: gitRoot, isDirectory: true))
    }
    let pinned = projectGit?.worktreeBaseRef.flatMap { branches.refs.contains($0) ? $0 : nil }
    let options = IPC.WorktreeOptions(
      baseRefs: branches.refs,
      localBranches: branches.localBranches,
      heldBranches: project.worktrees.compactMap(\.branch),
      defaultBaseRef: pinned ?? branches.defaultRemoteRef,
      fetchOrigin: projectGit?.fetchRemoteOnWorktreeCreate ?? settings.worktree.fetchRemoteOnCreate,
      copyIgnored: projectGit?.copyIgnoredOnWorktreeCreate ?? settings.worktree.copyIgnoredOnCreate,
      copyUntracked: projectGit?.copyUntrackedOnWorktreeCreate ?? settings.worktree.copyUntrackedOnCreate,
      supportsCopy: !project.isRemote
    )
    do {
      return .unary(try JSONValue.encoded(options))
    } catch {
      return .failed(.internal("encode worktree options: \(error)"))
    }
  }
}
