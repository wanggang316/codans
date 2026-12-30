import CodansCore
import Foundation

/// One row in the Command Palette.
///
/// Items are rebuilt from live state on every palette open; `id` is the
/// only field that persists across rebuilds (used as the recency map key),
/// so it must be stable across launches for parameterized Kinds — e.g.
/// `"worktree.select.<uuid>"` not `"worktree.select.<index>"`.
struct CommandPaletteItem: Equatable, Identifiable {
  let id: String
  let title: String
  let subtitle: String?
  /// Extra text matched by the fuzzy scorer at title-level priority but
  /// never shown in the row. Lets an item rank on terms absent from its
  /// visible title — e.g. a worktree switch item carries its Project name
  /// and "switch worktree" here so a Project-name query surfaces it instead of
  /// burying it in the lower subtitle band. `nil` matches the title only.
  let searchText: String?
  /// Extra whole terms matched like `searchText`, each scored on its own so a
  /// term match does not depend on the rest of the item's text. A worktree
  /// switch item carries its Project name (so all of one Project's items tie
  /// on a Project-name query) and, for a Remote Project, the host's display
  /// authority (so a host query lists that host's worktrees).
  let searchTerms: [String]
  let icon: String
  /// Hardcoded display hint, used as a fallback when `commandID` is unset or the env-injected
  /// resolved-shortcut map has no binding for that ID. Registry-tracked actions should pass
  /// `commandID` instead so users see their custom rebinds in the palette.
  let shortcut: KeyEquivalentDescriptor?
  /// Identifier into the shortcut registry. When set, the row view derives the chord display
  /// from `@Environment(\.resolvedShortcuts)` so user rebinds and disables flow through to
  /// the palette hint without rebuilding the items.
  let commandID: CommandID?
  let priorityTier: Int
  /// When true, the item is excluded from the empty-query list. Reserved
  /// for sharp-edge commands (e.g. "Close Current Worktree") that should
  /// not surface by accident the moment the user opens the palette.
  let hiddenWhenQueryEmpty: Bool
  /// Host display authority (`user@host[:port]`) of the Remote Project this
  /// item switches to. When set, the row shows the Remote Project marker.
  let remoteAuthority: String?
  /// Set on a worktree switch item: the row draws the Worktree the way the
  /// detail header does instead of the generic glyph + title + subtitle.
  let worktreeRow: WorktreeRow?
  /// Position in the sidebar (Project, then Worktree row). Breaks ties
  /// between same-score items so one Project's items stay together.
  let sidebarOrder: SidebarOrder?
  let kind: Kind

  /// Open-time snapshot of a switch target. Unread state is not here: the
  /// row reads it live from the notification rollup, as the header does.
  struct WorktreeRow: Equatable {
    let worktreeID: WorktreeID
    let identity: WorktreeIdentity
    let snapshot: PullRequestSnapshot?
    let gitPlatformKind: GitPlatformKind?
  }

  struct SidebarOrder: Comparable {
    let project: Int
    let worktree: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
      (lhs.project, lhs.worktree) < (rhs.project, rhs.worktree)
    }
  }

  init(
    id: String,
    title: String,
    subtitle: String? = nil,
    searchText: String? = nil,
    searchTerms: [String] = [],
    icon: String,
    shortcut: KeyEquivalentDescriptor? = nil,
    commandID: CommandID? = nil,
    priorityTier: Int = 100,
    hiddenWhenQueryEmpty: Bool = false,
    remoteAuthority: String? = nil,
    worktreeRow: WorktreeRow? = nil,
    sidebarOrder: SidebarOrder? = nil,
    kind: Kind
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.searchText = searchText
    self.searchTerms = searchTerms
    self.icon = icon
    self.shortcut = shortcut
    self.commandID = commandID
    self.priorityTier = priorityTier
    self.hiddenWhenQueryEmpty = hiddenWhenQueryEmpty
    self.remoteAuthority = remoteAuthority
    self.worktreeRow = worktreeRow
    self.sidebarOrder = sidebarOrder
    self.kind = kind
  }

  enum Kind: Equatable {
    // App
    case openSettings
    case checkForUpdates
    case quit
    case openProject
    case cloneRepository
    case newWorkspace
    case newAgent
    case showUnreadNotifications
    case toggleSidebar
    case openGhosttyConfig
    case refreshAllProjects

    // Worktree
    case selectWorktree(ProjectID, WorktreeID)
    case closeCurrentWorktree
    case refreshCurrentWorktree
    case toggleDiffInspector
    case toggleChanges
    // Worktree actions that operate on the current selection. They carry no
    // payload — `RootFeature.route` resolves `state.selection` (and the
    // catalog where a parameter like the pin state is needed) at activation,
    // mirroring `closeCurrentWorktree` / `refreshCurrentWorktree` above.
    case newWorktree
    case copyCurrentWorktreePath
    case revealCurrentWorktreeInSidebar
    case archiveCurrentWorktree
    case toggleCurrentWorktreePinned
    case openCurrentPR
    case openCurrentProjectOnGitPlatform
    case showArchivedWorktrees

    // Project — current-selection batch / maintenance actions. `route`
    // resolves `state.selection.projectID`; the merged-batch variants also
    // compute their target worktree IDs from the catalog + Pull Request snapshots.
    case openProjectSettings
    case pruneStaleWorktrees
    case archiveAllMergedWorktrees
    case removeAllMergedWorktrees
    case removeCurrentProject

    // Editor
    case openCurrentWorktreeInDefaultEditor
    case openCurrentWorktreeIn(EditorID)
    case revealCurrentWorktreeInFinder

    // Project Scripts — one Kind per `ProjectSettings.scripts` entry under
    // the active Project. Carries the selection's `(projectID, worktreeID)`
    // so the route runs against the exact selection that built the item,
    // even if the user changes selection between palette open and activation.
    case runProjectScript(ProjectID, WorktreeID, ScriptDefinition.ID)

    // Global Commands — one Kind per `GeneralSettings.globalScripts` entry.
    // Like `runProjectScript`, carries the selection's `(projectID,
    // worktreeID)` so the global command runs in the exact Worktree that
    // built the item even if the selection changes before activation.
    case runGlobalScript(ProjectID, WorktreeID, ScriptDefinition.ID)

    // Agents — one Kind per enabled `AgentProfile`, launched in the exact
    // Worktree that built the item (same staleness rationale as scripts).
    case launchAgentProfile(ProjectID, WorktreeID, UUID)
    // Hand the focused pane's task to another agent. The source pane is
    // resolved at activation from the palette's focused pane.
    case handOff

    // Agent Workflows — one Kind per definition visible to the selected
    // Worktree, identified by workflow id (stable across launches, unlike
    // the file path, which shadowing can move between scopes). Carries the
    // selection for the same staleness reason as scripts.
    case runWorkflow(ProjectID, WorktreeID, String)

    // Cancels an active workflow run, wherever its worktree is. The run
    // id is captured when the item is built (`WorkflowClient.activeRuns`).
    case cancelWorkflow(UUID)

    // Pane / Window (thin wrappers over the existing request enums)
    case paneAction(PaneActionRequest)
    case windowAction(WindowActionRequest)
  }
}
