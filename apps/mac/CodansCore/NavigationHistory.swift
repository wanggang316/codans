import Foundation

/// The Back and Forward stacks of Worktree selections that persist across
/// launches in `<AppDirectories.stateDirectory>/navigation-history.json`
/// (ADR 0011). Both stacks are oldest first: the last entry is the nearest
/// step.
public nonisolated struct NavigationHistory: Codable, Equatable, Sendable {
  /// One visited Worktree selection.
  public struct Entry: Codable, Equatable, Sendable {
    public let projectID: ProjectID?
    public let worktreeID: WorktreeID

    public init(projectID: ProjectID?, worktreeID: WorktreeID) {
      self.projectID = projectID
      self.worktreeID = worktreeID
    }
  }

  /// Maximum number of entries in each stack, in memory and on disk.
  public static let cap = 50

  public static let empty = NavigationHistory(back: [], forward: [])

  public var back: [Entry]
  public var forward: [Entry]

  public init(back: [Entry], forward: [Entry]) {
    self.back = back
    self.forward = forward
  }

  /// Keeps the newest `cap` entries of `stack`; the oldest go first.
  public static func capped<Element>(_ stack: [Element]) -> [Element] {
    stack.count > cap ? Array(stack.suffix(cap)) : stack
  }

  /// Both stacks capped.
  public func capped() -> NavigationHistory {
    NavigationHistory(back: Self.capped(back), forward: Self.capped(forward))
  }

  /// Removes entries whose Worktree is not in `catalog`. Archived Worktrees
  /// are still in the catalog, so their entries stay: they become landable
  /// again when the Worktree is unarchived.
  public func pruned(to catalog: Catalog) -> NavigationHistory {
    var known = Set<WorktreeID>()
    for project in catalog.projects {
      for worktree in project.worktrees {
        known.insert(worktree.id)
      }
    }
    return NavigationHistory(
      back: back.filter { known.contains($0.worktreeID) },
      forward: forward.filter { known.contains($0.worktreeID) }
    )
  }
}

/// Read / write for `navigation-history.json`. History is convenience
/// state: a missing, corrupt, or newer-version file gives empty history and
/// never blocks launch.
public nonisolated enum NavigationHistoryFile {
  public static let currentVersion = 1

  /// `<AppDirectories.stateDirectory>/navigation-history.json`.
  public static func defaultURL(
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) -> URL {
    AppDirectories.stateDirectory(home: home)
      .appendingPathComponent("navigation-history.json", isDirectory: false)
  }

  /// Loads the history at `url`, capped. A corrupt or newer-version file is
  /// moved into `backups/` and gives `.loaded(.empty)`. `.locked` means the
  /// unreadable file is still in place, so the caller must not write.
  public static func load(
    from url: URL,
    fileManager: FileManager = .default
  ) -> VersionedFile.LoadResult<NavigationHistory> {
    let result = VersionedFile.load(
      NavigationHistory.self,
      at: url,
      currentVersion: currentVersion,
      empty: .empty,
      unreadable: .backUp,
      fileManager: fileManager
    )
    switch result {
    case .loaded(let history): return .loaded(history.capped())
    case .locked: return .locked
    }
  }

  public static func save(_ history: NavigationHistory, to url: URL) throws {
    try VersionedFile.write(history.capped(), to: url, version: currentVersion)
  }
}
