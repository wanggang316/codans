import CodansCore
import Foundation

extension IPC {
  /// Params for every `hierarchy.describe*` method: the entity's id, located
  /// anywhere in the catalog. Ids are globally unique, so the caller never
  /// has to spell the containers.
  public struct DescribeRequest: Codable, Equatable, Sendable {
    public let id: UUID

    public init(id: UUID) {
      self.id = id
    }
  }

  /// `hierarchy.worktreeOptions`: what the New Worktree form of a project
  /// offers and starts from, so a remote New Agent page can show the same
  /// choices as the Mac's dialog.
  public struct WorktreeOptions: Codable, Equatable, Sendable {
    /// Refs a new branch can start from, in git's order: local branches and
    /// remote-tracking refs.
    public let baseRefs: [String]
    public let localBranches: [String]
    /// Branches a worktree of the project holds, archived ones included. A
    /// new worktree cannot check any of them out.
    public let heldBranches: [String]
    /// The base ref the form preselects: the project's pinned one, else the
    /// repository's default remote branch.
    public let defaultBaseRef: String?
    /// The project's effective defaults for the three switches.
    public let fetchOrigin: Bool
    public let copyIgnored: Bool
    public let copyUntracked: Bool
    /// False where copying does not apply (a project on another host).
    public let supportsCopy: Bool

    public init(
      baseRefs: [String], localBranches: [String], heldBranches: [String], defaultBaseRef: String?,
      fetchOrigin: Bool, copyIgnored: Bool, copyUntracked: Bool, supportsCopy: Bool
    ) {
      self.baseRefs = baseRefs
      self.localBranches = localBranches
      self.heldBranches = heldBranches
      self.defaultBaseRef = defaultBaseRef
      self.fetchOrigin = fetchOrigin
      self.copyIgnored = copyIgnored
      self.copyUntracked = copyUntracked
      self.supportsCopy = supportsCopy
    }
  }

  /// `hierarchy.describeProject`. Ids are plain UUID strings so the CLI's
  /// `--json` prints the same shape every other verb does.
  public struct ProjectDescription: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let canonicalName: String
    public let rootPath: String
    public let gitRoot: String?
    /// The Remote Project's SSH host address; nil on This Mac. Kept for
    /// older CLIs; `host` names the Host record.
    public let remoteHost: String?
    /// The Host the Project is on. Nil from an app that predates Host
    /// records.
    public let host: HostRef?
    public let isSelected: Bool
    public let selectedWorktreeID: String?
    public let worktreeCount: Int
    public let archivedWorktreeCount: Int
    public let tagIDs: [String]

    public init(
      id: String,
      name: String,
      canonicalName: String,
      rootPath: String,
      gitRoot: String?,
      remoteHost: String?,
      host: HostRef? = nil,
      isSelected: Bool,
      selectedWorktreeID: String?,
      worktreeCount: Int,
      archivedWorktreeCount: Int,
      tagIDs: [String]
    ) {
      self.id = id
      self.name = name
      self.canonicalName = canonicalName
      self.rootPath = rootPath
      self.gitRoot = gitRoot
      self.remoteHost = remoteHost
      self.host = host
      self.isSelected = isSelected
      self.selectedWorktreeID = selectedWorktreeID
      self.worktreeCount = worktreeCount
      self.archivedWorktreeCount = archivedWorktreeCount
      self.tagIDs = tagIDs
    }
  }

  /// `hierarchy.describeWorktree`.
  public struct WorktreeDescription: Codable, Equatable, Sendable {
    public let id: String
    public let projectID: String
    public let projectName: String
    public let name: String
    public let path: String
    public let branch: String?
    public let isArchived: Bool
    public let isPinned: Bool
    public let isSelected: Bool
    public let selectedTabID: String?
    public let tabCount: Int
    /// The row's group and role inside a workspace; nil elsewhere.
    public let workspaceGroup: WorkspaceGroupRef?

    public init(
      id: String,
      projectID: String,
      projectName: String,
      name: String,
      path: String,
      branch: String?,
      isArchived: Bool,
      isPinned: Bool,
      isSelected: Bool,
      selectedTabID: String?,
      tabCount: Int,
      workspaceGroup: WorkspaceGroupRef? = nil
    ) {
      self.id = id
      self.projectID = projectID
      self.projectName = projectName
      self.name = name
      self.path = path
      self.branch = branch
      self.isArchived = isArchived
      self.isPinned = isPinned
      self.isSelected = isSelected
      self.selectedTabID = selectedTabID
      self.tabCount = tabCount
      self.workspaceGroup = workspaceGroup
    }
  }

  /// `hierarchy.describeTab`. `title` is what the sidebar shows (the user's
  /// name, else the last live title); `name` is only the user-set part.
  public struct TabDescription: Codable, Equatable, Sendable {
    public let id: String
    public let handle: String?
    public let projectID: String
    public let worktreeID: String
    public let title: String?
    public let name: String?
    public let isSelected: Bool
    public let focusedPaneID: String?
    public let paneIDs: [String]

    public init(
      id: String,
      handle: String?,
      projectID: String,
      worktreeID: String,
      title: String?,
      name: String?,
      isSelected: Bool,
      focusedPaneID: String?,
      paneIDs: [String]
    ) {
      self.id = id
      self.handle = handle
      self.projectID = projectID
      self.worktreeID = worktreeID
      self.title = title
      self.name = name
      self.isSelected = isSelected
      self.focusedPaneID = focusedPaneID
      self.paneIDs = paneIDs
    }
  }

  /// `hierarchy.describePane`. `workingDirectory` is the live shell
  /// directory when the surface has reported one, else the creation-time
  /// one. `isLive` says whether the pane's terminal (its daemon) runs;
  /// `isAttached` says whether a surface renders it (absent from older apps).
  public struct PaneDescription: Codable, Equatable, Sendable {
    public let id: String
    public let handle: String?
    public let projectID: String
    public let worktreeID: String
    public let tabID: String
    public let workingDirectory: String
    public let initialCommand: String?
    public let labels: [String]
    public let agent: String?
    public let agentSessionID: String?
    public let isLive: Bool
    public let isFocused: Bool
    public let isAttached: Bool?

    public init(
      id: String,
      handle: String?,
      projectID: String,
      worktreeID: String,
      tabID: String,
      workingDirectory: String,
      initialCommand: String?,
      labels: [String],
      agent: String?,
      agentSessionID: String?,
      isLive: Bool,
      isFocused: Bool,
      isAttached: Bool? = nil
    ) {
      self.id = id
      self.handle = handle
      self.projectID = projectID
      self.worktreeID = worktreeID
      self.tabID = tabID
      self.workingDirectory = workingDirectory
      self.initialCommand = initialCommand
      self.labels = labels
      self.agent = agent
      self.agentSessionID = agentSessionID
      self.isLive = isLive
      self.isFocused = isFocused
      self.isAttached = isAttached
    }
  }

  /// Params for `hierarchy.listFiles`: one directory of a project's working
  /// tree. With `worktreeID` the tree is that worktree; without it, the
  /// project's main checkout or its one directory. `path` is relative to
  /// the tree's root; absent is the root.
  public struct FileListRequest: Codable, Equatable, Sendable {
    public let projectID: ProjectID
    public let worktreeID: WorktreeID?
    public let path: String?

    public init(projectID: ProjectID, worktreeID: WorktreeID? = nil, path: String? = nil) {
      self.projectID = projectID
      self.worktreeID = worktreeID
      self.path = path
    }
  }

  public struct FileEntry: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    public let isDirectory: Bool

    public var id: String { name }

    public init(name: String, isDirectory: Bool) {
      self.name = name
      self.isDirectory = isDirectory
    }
  }

  public struct FileListResponse: Codable, Equatable, Sendable {
    /// The listed directory, relative to the tree's root; empty is the root.
    public let path: String
    /// Directories first, each group by name.
    public let entries: [FileEntry]
    /// The directory has more entries than one answer carries.
    public let isTruncated: Bool

    public init(path: String, entries: [FileEntry], isTruncated: Bool) {
      self.path = path
      self.entries = entries
      self.isTruncated = isTruncated
    }
  }
}
