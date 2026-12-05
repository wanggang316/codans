import Foundation

extension IPC {
  /// How far a method may be exposed to a paired remote device (the LAN
  /// gateway). Local callers on the Unix socket are never gated by this.
  public enum RemoteTier: String, Codable, Hashable, Sendable, CaseIterable {
    /// Callable by every paired device.
    case readOnly
    /// Callable only by devices paired with the interactive permission.
    case interactive
    /// Never callable remotely, whatever the device's permission.
    case localOnly
  }

  /// The permission a paired device holds. A device may call a method when
  /// `permission.allows(method.remoteTier)`.
  public enum RemotePermission: String, Codable, Hashable, Sendable, CaseIterable {
    case readOnly
    case interactive

    public func allows(_ tier: RemoteTier) -> Bool {
      switch (self, tier) {
      case (_, .readOnly): return true
      case (.interactive, .interactive): return true
      case (.readOnly, .interactive): return false
      case (_, .localOnly): return false
      }
    }

    public func allows(_ method: Method) -> Bool {
      allows(method.remoteTier)
    }
  }
}

extension IPC.Method {
  /// Remote exposure of this method. Deliberately an exhaustive switch with
  /// no `default`: adding a method does not compile until someone decides
  /// whether a phone may call it. See the iOS companion design doc's
  /// permission tiers for the reasoning behind each group.
  public var remoteTier: IPC.RemoteTier {
    switch self {
    // Reads: state a paired device needs to render the hierarchy and
    // agents, plus the handshake and health probes.
    case .systemHello, .systemPing, .systemVersion, .systemStatus,
      .hierarchyListProjects, .hierarchyListWorktrees, .hierarchyListTabs,
      .hierarchyListPanes, .hierarchyListTags,
      .hierarchyDescribeProject, .hierarchyDescribeWorktree, .hierarchyDescribeTab,
      .hierarchyDescribePane,
      .hierarchyResolveAlias, .hierarchyResolvePaneLabel, .hierarchyResolveWorktreeGlob,
      .hierarchyWorktreeOptions, .hierarchyListFiles,
      .agentListStates, .agentListProfiles, .agentListSkills,
      .agentAttachTranscript, .agentReadTranscript,
      .paneRead, .paneInfo, .paneAttachStream,
      .terminalReadText,
      .workspaceDescribe,
      .projectListScripts,
      .eventsSubscribe:
      return .readOnly

    // Typing into a pane and navigating: equivalent to shell access, so
    // opt-in per device.
    // Creating a worktree runs git on the Mac but only ever adds: the
    // router further limits a remote caller to a branch name, so it cannot
    // choose where on disk the worktree lands.
    // Renaming and closing tabs and panes is managing what the device can
    // already type into; closing ends the pane's shell, so the phone
    // confirms first.
    // A seat's size and lead lay the pane out for the device's screen,
    // which only a device that may type needs.
    // A worktree's label and pin are catalog fields: they change how the
    // list reads and nothing on disk or in git, and the Mac can set them
    // back. Archive hides a worktree and stops its terminals: the folder,
    // the branch and the panes stay, and the Mac restores it (D79). It can
    // run the project's archive script, which is the user's own command
    // for this step, as `agent.launch` runs the user's own agent command.
    case .terminalSendInput, .terminalSendKey, .terminalSendEvents,
      .paneSetStreamSize, .paneClaimSize, .paneInput,
      .agentLaunch, .hierarchyCreateWorktree,
      .hierarchyActivateWorktree, .hierarchyActivateTab, .hierarchyFocusPane,
      .hierarchyCreateTab, .hierarchyOpenPane, .hierarchySplitPane,
      .hierarchyZoomPane, .hierarchyUnzoomPane,
      .hierarchyRenameTab, .hierarchyCloseTab, .hierarchyClosePane,
      .hierarchyRenameWorktree, .hierarchySetWorktreePinned, .hierarchyArchiveWorktree:
      return .interactive

    // Never remote: destroys data, persists commands that later run as the
    // user, acts outside codans' own window, or widens one keystroke's
    // blast radius beyond the pane on screen.
    case .systemQuit,
      .editorDescribe, .editorOpen, .editorSetGlobalDefault, .editorSetProjectDefault,
      .hierarchyRemoveProject, .hierarchyRemoveWorktree, .hierarchyPruneWorktrees,
      .projectAddScript, .projectUpdateScript, .projectRemoveScript,
      .workspaceRemove,
      .terminalBroadcastInput, .terminalSendRawBytes:
      return .localOnly

    // Not remote in v1; promoting any of these needs a design change.
    // `agent.wait` blocks its connection and the event stream answers the
    // same question. `terminal.retryPane` has no handler: the runtime's
    // retry only clears crash-loop bookkeeping and does not restart an
    // exited shell, so there is nothing useful to expose yet.
    case .hierarchyAddProject, .hierarchyRenameProject, .hierarchySetProjectEditor,
      .hierarchyResizePane, .hierarchySetPaneLabels,
      .hierarchyCreateTag, .hierarchyRenameTag, .hierarchyRecolorTag, .hierarchyRemoveTag,
      .hierarchySetProjectTags, .hierarchySetActiveTagFilter,
      .paneClose,
      .terminalResetPane, .terminalRetryPane,
      .workspaceCreate, .workspaceAdd, .workspaceDrop,
      .workspaceCreateGroup, .workspaceDeleteGroup, .workspaceCheckGroupDeletion,
      .handoffSave, .handoffTo,
      .agentWait,
      .workflowList, .workflowRun, .workflowStatus, .workflowDeliver, .workflowResolve,
      .workflowCancel, .workflowListRuns:
      return .localOnly
    }
  }
}
