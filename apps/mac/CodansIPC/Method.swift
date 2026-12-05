import Foundation

extension IPC {
  /// Every RPC method. Raw values are the on-wire method strings — lowercase
  /// dotted identifiers. Both client and server switch on this enum, never on
  /// the raw string.
  ///
  /// `skill.*` methods are intentionally absent — the skill surface is deferred.
  public enum Method: String, Codable, Hashable, Sendable, CaseIterable {
    // system
    case systemHello = "system.hello"
    case systemPing = "system.ping"
    case systemVersion = "system.version"
    case systemStatus = "system.status"
    case systemQuit = "system.quit"

    // editor — `editor.*` IPC surface. Handlers live in `EditorHandlers`;
    // `MethodRouter` dispatches each case. `setGlobalDefault` and
    // `setProjectDefault` are distinct verbs (global vs per-Project override).
    case editorDescribe = "editor.describe"
    case editorOpen = "editor.open"
    case editorSetGlobalDefault = "editor.setGlobalDefault"
    case editorSetProjectDefault = "editor.setProjectDefault"

    // project — per-Project settings reads/writes that live in
    // `settings.json` (owned by `SettingsStore`), distinct from the
    // catalog-backed `hierarchy.*` surface. Handlers live in
    // `ProjectHandlers`. `listScripts` reads `ProjectSettings.scripts`.
    case projectListScripts = "project.listScripts"
    case projectAddScript = "project.addScript"
    case projectUpdateScript = "project.updateScript"
    case projectRemoveScript = "project.removeScript"

    // agent — launch presets from `Settings.agents`. Handlers live in
    // `AgentHandlers`. `launch` renders the profile through the same
    // pipeline the toolbar Agents menu uses, optionally seeded with a
    // kickoff prompt.
    case agentListProfiles = "agent.listProfiles"
    case agentListSkills = "agent.listSkills"
    case agentLaunch = "agent.launch"
    // `listStates` reads the Agents View's per-pane runtime state; `wait`
    // blocks server-side until a pane's agent reaches a condition or the
    // request's deadline passes.
    case agentListStates = "agent.listStates"
    case agentWait = "agent.wait"
    // A pane's conversation, read from its agent's own session record, so
    // another device can show it as a chat. `attachTranscript` is a
    // streaming call (wire types in `AgentTranscriptWireTypes.swift`);
    // `readTranscript` is one page of it (protocol minor 5).
    case agentAttachTranscript = "agent.attachTranscript"
    case agentReadTranscript = "agent.readTranscript"

    // handoff — agent-to-agent transition over `.codans/handoff/`. The
    // source pane is resolved by the CLI (`current` → caller pane);
    // handlers live in `HandoffHandlers`.
    case handoffSave = "handoff.save"
    case handoffTo = "handoff.to"

    // workspace — multi-repository workspaces. `create` / `add` / `drop`
    // edit the source projects; `createGroup` / `deleteGroup` create and
    // delete the checkouts of a named group. Handlers live in
    // `WorkspaceHandlers` and call `WorkspaceClient` only.
    case workspaceCreate = "workspace.create"
    case workspaceAdd = "workspace.add"
    case workspaceDrop = "workspace.drop"
    case workspaceRemove = "workspace.remove"
    case workspaceDescribe = "workspace.describe"
    case workspaceCreateGroup = "workspace.createGroup"
    case workspaceCheckGroupDeletion = "workspace.checkGroupDeletion"
    case workspaceDeleteGroup = "workspace.deleteGroup"

    // workflow — multi-agent runs driven by `<id>.workflow.yaml` files.
    // `list` / `run` / `listRuns` scope by worktree (or the caller's pane);
    // `status` / `deliver` attribute an argument-less call to the caller's
    // pane the way `handoff` does. `validate` never touches IPC — the CLI
    // parses offline. Handlers live in `WorkflowHandlers`.
    case workflowList = "workflow.list"
    case workflowRun = "workflow.run"
    case workflowStatus = "workflow.status"
    case workflowDeliver = "workflow.deliver"
    case workflowResolve = "workflow.resolve"
    case workflowCancel = "workflow.cancel"
    case workflowListRuns = "workflow.listRuns"

    // hierarchy — reads
    case hierarchyListProjects = "hierarchy.listProjects"
    case hierarchyListWorktrees = "hierarchy.listWorktrees"
    case hierarchyListTabs = "hierarchy.listTabs"
    case hierarchyListPanes = "hierarchy.listPanes"
    case hierarchyListTags = "hierarchy.listTags"
    case hierarchyDescribeProject = "hierarchy.describeProject"
    case hierarchyDescribeWorktree = "hierarchy.describeWorktree"
    case hierarchyDescribeTab = "hierarchy.describeTab"
    case hierarchyDescribePane = "hierarchy.describePane"
    case hierarchyResolveAlias = "hierarchy.resolveAlias"
    case hierarchyResolvePaneLabel = "hierarchy.resolvePaneLabel"
    case hierarchyResolveWorktreeGlob = "hierarchy.resolveWorktreeGlob"
    case hierarchyWorktreeOptions = "hierarchy.worktreeOptions"
    case hierarchyListFiles = "hierarchy.listFiles"

    // hierarchy — mutations
    case hierarchyAddProject = "hierarchy.addProject"
    case hierarchyRemoveProject = "hierarchy.removeProject"
    case hierarchyRenameProject = "hierarchy.renameProject"
    case hierarchySetProjectEditor = "hierarchy.setProjectEditor"
    case hierarchyCreateWorktree = "hierarchy.createWorktree"
    case hierarchyRemoveWorktree = "hierarchy.removeWorktree"
    case hierarchyActivateWorktree = "hierarchy.activateWorktree"
    case hierarchyRenameWorktree = "hierarchy.renameWorktree"
    case hierarchySetWorktreePinned = "hierarchy.setWorktreePinned"
    case hierarchyArchiveWorktree = "hierarchy.archiveWorktree"
    case hierarchyPruneWorktrees = "hierarchy.pruneWorktrees"
    case hierarchyCreateTab = "hierarchy.createTab"
    case hierarchyCloseTab = "hierarchy.closeTab"
    case hierarchyActivateTab = "hierarchy.activateTab"
    case hierarchyRenameTab = "hierarchy.renameTab"
    case hierarchyOpenPane = "hierarchy.openPane"
    case hierarchySplitPane = "hierarchy.splitPane"
    case hierarchyClosePane = "hierarchy.closePane"
    case hierarchyFocusPane = "hierarchy.focusPane"
    case hierarchyResizePane = "hierarchy.resizePane"
    case hierarchyZoomPane = "hierarchy.zoomPane"
    case hierarchyUnzoomPane = "hierarchy.unzoomPane"
    case hierarchySetPaneLabels = "hierarchy.setPaneLabels"
    case hierarchyCreateTag = "hierarchy.createTag"
    case hierarchyRenameTag = "hierarchy.renameTag"
    case hierarchyRecolorTag = "hierarchy.recolorTag"
    case hierarchyRemoveTag = "hierarchy.removeTag"
    case hierarchySetProjectTags = "hierarchy.setProjectTags"
    case hierarchySetActiveTagFilter = "hierarchy.setActiveTagFilter"

    // pane — `pane.close` is the explicit-termination verb that owns the
    // zmx daemon lifecycle: it waits for the daemon to go and reaps its
    // sessions.json entry. `hierarchy.closePane` above also ends the
    // pane's shell (it kills the daemon too) but does neither of those
    // extra steps. `pane.info`
    // and `pane.read` probe the daemon directly so VT-fidelity tests
    // can assert byte-level state (cursor, modes, serialized history)
    // that libghostty's parsed-text surface does not expose.
    case paneClose = "pane.close"
    case paneInfo = "pane.info"
    case paneRead = "pane.read"
    // Streaming: a live, read-only mirror of the pane's terminal as
    // `TerminalStreamFrame`s (wire types in `TerminalStreamWireTypes.swift`).
    case paneAttachStream = "pane.attachStream"
    // A stream caller's terminal seat: its grid, the lead (and so the
    // pane's size), and input typed through it (protocol minor 4).
    case paneSetStreamSize = "pane.setStreamSize"
    case paneClaimSize = "pane.claimSize"
    case paneInput = "pane.input"

    // events — server-push subscription. `subscribe` is a streaming call:
    // a snapshot frame first, then debounced change frames until either
    // side closes (wire types in `EventsWireTypes.swift`).
    case eventsSubscribe = "events.subscribe"

    // terminal
    case terminalSendInput = "terminal.sendInput"
    case terminalSendKey = "terminal.sendKey"
    // An ordered batch of keys (W3C codes with modifiers), typed text,
    // pastes and delays (wire types in `TerminalInputEvent.swift`).
    case terminalSendEvents = "terminal.sendEvents"
    case terminalSendRawBytes = "terminal.sendRawBytes"
    case terminalBroadcastInput = "terminal.broadcastInput"
    case terminalReadText = "terminal.readText"
    case terminalRetryPane = "terminal.retryPane"
    case terminalResetPane = "terminal.resetPane"
  }
}
