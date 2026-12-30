import CodansCore
import Testing

@testable import Codans

/// `WorktreeIdentity` holds the rules the worktree detail header and the
/// Command Palette switch rows share: icon, headline, and context row.
@MainActor
struct WorktreeIdentityTests {
  @Test
  func worktreeShowsBranchAndFolderName() {
    let project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme", color: .blue)
    let worktree = Worktree(name: "login-wt", path: "/tmp/acme-login", branch: "feat/login")
    let identity = WorktreeIdentity(worktree: worktree, project: project)
    #expect(identity.headline == "feat/login")
    #expect(identity.context == .worktree(name: "login-wt"))
    #expect(identity.contextText == "login-wt · Acme")
    #expect(identity.icon == .worktree(glyph: .gitAnchor, isDefaultBranch: false))
    #expect(identity.projectColor == .blue)
    #expect(identity.remoteAuthority == nil)
    #expect(identity.hasBranch)
  }

  /// A folder named after its branch would restate the headline.
  @Test
  func folderNamedAfterBranchShowsProjectOnly() {
    let project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let worktree = Worktree(name: "feature", path: "/tmp/acme-feature", branch: "feature")
    let identity = WorktreeIdentity(worktree: worktree, project: project)
    #expect(identity.context == .projectOnly)
    #expect(identity.contextText == "Acme")
    #expect(identity.projectColor == nil)
  }

  @Test
  func mainCheckoutWearsTheDefaultBranchStar() {
    let project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let main = Worktree(name: "acme", path: "/tmp/acme", branch: "main")
    let identity = WorktreeIdentity(worktree: main, project: project)
    #expect(identity.icon == .worktree(glyph: .gitAnchor, isDefaultBranch: true))
  }

  @Test
  func detachedHeadUsesTheCommitTitle() {
    let project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let worktree = Worktree(name: "wt", path: "/tmp/acme-wt", headSHA: "0123456789abcdef")
    let identity = WorktreeIdentity(worktree: worktree, project: project)
    #expect(identity.headline == "Detached HEAD @0123456")
    #expect(identity.context == .worktree(name: "wt"))
  }

  @Test
  func remoteProjectCarriesHostAuthority() {
    let project = Project(
      name: "linko", rootPath: "/srv/linko", gitRoot: "/srv/linko",
      remoteHost: RemoteHost(alias: "box", username: "dev", port: 2222))
    let worktree = Worktree(name: "main", path: "/srv/linko-main", branch: "main")
    #expect(WorktreeIdentity(worktree: worktree, project: project).remoteAuthority == "dev@box:2222")
  }

  /// A folder root names the Project and wears the Project's own icon.
  @Test
  func folderRootNamesTheProject() {
    var project = Project(name: "Notes", rootPath: "/tmp/notes", color: .green)
    let root = Worktree(name: "notes", path: "/tmp/notes")
    project.worktrees = [root]
    let identity = WorktreeIdentity(worktree: root, project: project)
    #expect(identity.headline == "Notes")
    #expect(identity.context == .folderKind("Folder"))
    #expect(identity.contextText == "Folder")
    #expect(
      identity.icon
        == .project(nil, .green, defaultSymbol: ProjectIconView.defaultSymbol(for: project.kind)))
    #expect(!identity.hasBranch)
  }

  @Test
  func workspaceGroupNamesTheGroup() {
    let groupID = WorkspaceGroupID()
    let terminal = Worktree(
      name: "feat", path: "/tmp/ws/feat",
      workspaceSlot: WorkspaceSlot(groupID: groupID, role: .groupTerminal))
    let project = Project(
      name: "WS", rootPath: "/tmp/ws", worktrees: [terminal], isWorkspace: true,
      workspaceGroups: [WorkspaceGroupRecord(id: groupID, name: "feat-x", kind: .named)])
    let identity = WorktreeIdentity(worktree: terminal, project: project)
    #expect(identity.headline == "feat-x")
    #expect(identity.context == .group)
    #expect(identity.contextText == "Group · WS")
    #expect(identity.icon == .worktree(glyph: .folder, isDefaultBranch: false))
    #expect(!identity.hasBranch)
  }
}
