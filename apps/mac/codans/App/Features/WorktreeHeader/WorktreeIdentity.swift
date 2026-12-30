import CodansCore

/// What names a Worktree in the detail header and in the Command Palette:
/// the leading icon, the headline, and the context row under it. Derived
/// from the catalog records only, so a palette snapshot and the live header
/// read the same record the same way. PR state and unread state are not part
/// of it: the header reads them live, the palette from its open-time snapshot.
struct WorktreeIdentity: Equatable {
  enum Icon: Equatable {
    /// The row stands for the Project itself (a folder root): draw the
    /// Project's own icon, as its sidebar row does.
    case project(ProjectIcon?, ProjectColor?, defaultSymbol: String)
    /// A worktree row icon (`WorktreeRowIcon`).
    case worktree(glyph: WorktreeRowIcon.LeadingGlyph, isDefaultBranch: Bool)
  }

  enum Context: Equatable {
    /// A folder root: "Folder" or "Workspace", with no Project name (the
    /// headline already names the Project).
    case folderKind(String)
    /// A Workspace group: "Group · project".
    case group
    /// "worktree name · project".
    case worktree(name: String)
    /// The worktree name equals the branch, so only the Project name shows.
    case projectOnly
  }

  let headline: String
  let icon: Icon
  let context: Context
  let projectName: String
  let projectColor: ProjectColor?
  /// Host display authority of a Remote Project; `nil` for a local one.
  let remoteAuthority: String?
  /// `true` when the headline is a branch. A folder root or a Workspace group
  /// has no branch to switch, so the header does not open the branch popover.
  let hasBranch: Bool

  init(worktree: Worktree, project: Project) {
    let isMainCheckout = worktree.path == project.rootPath
    let isSynthetic = isMainCheckout && project.gitRoot == nil
    let isFolderRoot = project.rowWorktree?.id == worktree.id
    let workspaceGroup = project.workspaceGroup(standingFor: worktree)

    if isFolderRoot {
      headline = project.name
    } else if let workspaceGroup {
      headline = workspaceGroup.name
    } else {
      // Detached HEAD shows the commit ("Detached HEAD @<short>"), as the
      // sidebar row does; "(detached)" only when even the SHA is unknown.
      headline = worktree.branch ?? worktree.detachedHeadTitle ?? "(detached)"
    }

    if isFolderRoot {
      icon = .project(
        project.icon, project.color, defaultSymbol: ProjectIconView.defaultSymbol(for: project.kind))
    } else if let workspaceGroup {
      // A group's folder draws what its sidebar row draws: the star for
      // `default`, a folder for a named group.
      let isDefault = workspaceGroup.kind == .default
      icon = .worktree(glyph: isDefault ? .gitAnchor : .folder, isDefaultBranch: isDefault)
    } else {
      icon = .worktree(
        glyph: isSynthetic ? .folder : .gitAnchor, isDefaultBranch: isMainCheckout && !isSynthetic)
    }

    // A worktree folder named after its branch (a common git-wt pattern)
    // would restate the headline, so only the Project name shows. Detached
    // HEAD has no branch, so its folder name always shows.
    if isFolderRoot {
      context = .folderKind(project.isWorkspace ? "Workspace" : "Folder")
    } else if workspaceGroup != nil {
      context = .group
    } else if worktree.name == (worktree.branch ?? "") {
      context = .projectOnly
    } else {
      context = .worktree(name: worktree.name)
    }

    projectName = project.name
    projectColor = project.color
    remoteAuthority = project.remoteHost?.displayAuthority
    hasBranch = !isFolderRoot && workspaceGroup == nil
  }

  /// The context row as plain text, for accessibility hints and search.
  var contextText: String {
    switch context {
    case .folderKind(let kind): kind
    case .group: "Group · \(projectName)"
    case .worktree(let name): "\(name) · \(projectName)"
    case .projectOnly: projectName
    }
  }
}
