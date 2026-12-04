import CodansIPC
import ComposableArchitecture
import SwiftUI

/// What the home screen's title menu and toolbar can open, owned by the
/// root view that presents the sheets.
struct HomeActions {
  var openAgents: () -> Void
  var openSettings: () -> Void
  var openPairing: () -> Void
  var openConnectionDetails: () -> Void
}

/// The workspace: Project → Worktree on the home list, the worktree's
/// terminal in the detail column. In compact width the columns collapse
/// into a stack and a worktree opens straight into its terminal (the pane
/// last viewed there, else the Mac's own choice); in regular width the list
/// is a sidebar beside the terminal. Only size class decides.
struct WorkspaceView: View {
  let store: StoreOf<AppFeature>
  let actions: HomeActions
  @Binding var selectedWorktreeID: String?
  @Binding var selectedPaneID: String?
  @Binding var paneMemory: PaneMemory

  /// A pane the composer just started that the hierarchy has not reported
  /// yet; selected as soon as it appears.
  @State private var pendingPaneID: String?
  @State private var isComposerOpen = false
  /// Counts recoveries from a dropped connection, for the haptic.
  @State private var reconnects = 0
  @State private var wasLive = false
  @State private var wasDropped = false

  @Environment(\.horizontalSizeClass) private var sizeClass

  private var health: ConnectionHealth { store.connection.health }
  private var canCompose: Bool { store.connection.terminalPermission == .interactive }

  var body: some View {
    NavigationSplitView {
      HomeList(
        store: store,
        selectedWorktreeID: $selectedWorktreeID,
        showsSelection: sizeClass == .regular,
        actions: actions,
        newAgent: { target in
          store.send(.composer(.targetSelected(target)))
          isComposerOpen = true
        },
        newTerminal: { projectID, worktreeID in
          // Go there first: the new pane is followed only where the person is.
          selectedWorktreeID = worktreeID
          store.send(.browser(.newTerminalTapped(projectID: projectID, worktreeID: worktreeID)))
        }
      )
      .navigationTitle(store.connection.activeGateway?.displayName ?? "Codans")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          HomeTitleMenu(store: store, actions: actions)
        }
        // The last session's permission: the button stays through a
        // reconnect (its Send waits for live) instead of flickering away.
        if canCompose, store.browser.hierarchy != nil {
          ToolbarItem(placement: .primaryAction) {
            Button("New Agent", systemImage: "square.and.pencil") { isComposerOpen = true }
              .accessibilityIdentifier("new-agent")
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
    } detail: {
      detail
        // Floating, not an inset: a connection that comes and goes must
        // not push the header and the terminal up and down.
        .overlay(alignment: .top) {
          // Without content the loading page already tells the story.
          if store.browser.hierarchy != nil {
            ConnectionFloatingNotice(
              health: health,
              retry: { store.send(.connection(.connectTapped)) },
              pairAgain: actions.openPairing
            )
          }
        }
    }
    .composerPresentation(isPresented: $isComposerOpen) {
      ComposerSheet(
        store: store.scope(state: \.composer, action: \.composer),
        projects: store.browser.projects,
        macName: store.connection.activeGateway?.displayName ?? "Mac",
        onLaunched: { launch in
          isComposerOpen = false
          if let paneID = launch.paneID {
            paneMemory.remember(pane: paneID, inWorktree: launch.worktreeID)
          }
          pendingPaneID = launch.paneID
          selectedWorktreeID = launch.worktreeID
          selectPendingPane()
        }
      )
    }
    .onChange(of: selectedWorktreeID) { _, _ in
      followSelection()
      resolvePane()
    }
    .onChange(of: selectedPaneID) { _, paneID in
      guard let paneID, let location = store.browser.location(ofPane: paneID) else { return }
      paneMemory.remember(pane: paneID, inWorktree: location.worktree.id)
    }
    .onChange(of: store.browser.hierarchy) { _, _ in
      selectPendingPane()
      resolvePane()
    }
    .task(id: store.browser.hierarchy?.projects.count) {
      followSelection()
      resolvePane()
    }
    .onChange(of: store.browser.openedTerminal) { _, opened in
      guard let opened else { return }
      store.send(.browser(.openedTerminalHandled))
      // Only where the person still is: they may have moved on meanwhile.
      guard opened.worktreeID == selectedWorktreeID else { return }
      paneMemory.remember(pane: opened.paneID, inWorktree: opened.worktreeID)
      pendingPaneID = opened.paneID
      selectPendingPane()
    }
    .onChange(of: health.isLive) { _, isLive in
      if isLive, wasDropped { reconnects += 1 }
      wasDropped = !isLive && (wasLive || wasDropped)
      wasLive = isLive
    }
    .sensoryFeedback(.impact(weight: .light), trigger: reconnects)
    .task {
      #if DEBUG
        if DemoMode.initialSheet == "composer" {
          try? await Task.sleep(for: .seconds(1.5))
          isComposerOpen = true
        }
      #endif
    }
  }

  // MARK: - Detail

  @ViewBuilder
  private var detail: some View {
    if let paneID = selectedPaneID, let location = store.browser.location(ofPane: paneID),
      location.worktree.id == selectedWorktreeID
    {
      if store.connection.supportsLiveTerminal {
        TerminalDetailView(store: store, selectedPaneID: $selectedPaneID, newAgent: openComposerOnSelection)
      } else {
        PaneDetailContainer(store: store, paneID: paneID)
          .safeAreaInset(edge: .top, spacing: 0) {
            if health.needsMacUpdate { LiveTerminalUnavailableNotice() }
          }
      }
    } else if let found = store.browser.worktree(id: selectedWorktreeID) {
      noTerminals(in: found.worktree, project: found.project)
    } else if store.browser.hierarchy == nil {
      // Nothing has arrived yet, so no selection can resolve: say what the
      // connection is doing instead of an empty page that never fills.
      WorkspaceLoadingView(
        health: health,
        retry: { store.send(.connection(.connectTapped)) }
      )
    } else {
      StateView(
        symbol: "sidebar.leading",
        title: "Choose a worktree",
        message: "Its terminal opens here, on the pane you last looked at.")
    }
  }

  /// A worktree with nothing open on the Mac. A device that may type can
  /// open its first terminal from here instead of walking to the Mac.
  private func noTerminals(in worktree: IPC.WorktreeSummary, project: IPC.ProjectSummary) -> some View {
    let browser = store.browser
    let isOpening = browser.openingTerminalInWorktree == worktree.id
    let failure = browser.openTerminalFailure.flatMap { $0.worktreeID == worktree.id ? $0.message : nil }
    let canOpen = canCompose && store.connection.supportsLiveTerminal
    return StateView(
      symbol: "terminal",
      title: "No terminals",
      message: failure ?? "\(worktree.name) has no open terminals on your Mac.",
      status: isOpening ? "Opening a terminal…" : nil,
      primary: canOpen && !isOpening
        ? .init("New Terminal", identifier: "worktree-new-terminal") {
          store.send(.browser(.newTerminalTapped(projectID: project.id, worktreeID: worktree.id)))
        } : nil,
      secondary: canCompose && !isOpening
        ? .init("New Agent…", identifier: "worktree-new-agent", perform: openComposerOnSelection) : nil
    )
    .disabled(!health.isLive)
    .navigationTitle(worktree.name)
    .navigationBarTitleDisplayMode(.inline)
  }

  /// The composer, aimed at the worktree on screen whatever it was last
  /// aimed at.
  private func openComposerOnSelection() {
    if let found = store.browser.worktree(id: selectedWorktreeID) {
      store.send(.composer(.targetSelected(.worktree(projectID: found.project.id, worktreeID: found.worktree.id))))
    }
    isComposerOpen = true
  }

  // MARK: - Selection

  /// Lands on the selected worktree's pane: an agent waiting for an
  /// answer, else the one last viewed here, else the worktree's agent,
  /// else the Mac's selected tab's focused pane, else the first.
  private func resolvePane() {
    guard let worktreeID = selectedWorktreeID, let found = store.browser.worktree(id: worktreeID) else { return }
    if let paneID = selectedPaneID, store.browser.location(ofPane: paneID)?.worktree.id == worktreeID { return }
    selectedPaneID = TerminalLayout.landingPane(
      in: found.worktree, remembered: paneMemory.pane(inWorktree: worktreeID),
      waiting: store.agents.waitingPane(inWorktree: worktreeID),
      agent: store.agents.leadingPane(inWorktree: worktreeID))
  }

  private func selectPendingPane() {
    guard let paneID = pendingPaneID,
      store.browser.location(ofPane: paneID)?.worktree.id == selectedWorktreeID
    else { return }
    pendingPaneID = nil
    selectedPaneID = paneID
  }

  /// The composer sends into the selected worktree, else the Mac's own
  /// selection; an explicit pick in the composer stays until the selection
  /// changes.
  private func followSelection() {
    let browser = store.browser
    if let found = browser.worktree(id: selectedWorktreeID) {
      store.send(.composer(.targetSelected(.worktree(projectID: found.project.id, worktreeID: found.worktree.id))))
      return
    }
    // Keep a target that still exists on the Mac (including a pending new
    // worktree in a project that still exists).
    if let target = store.composer.target, Self.exists(target, in: browser) { return }
    let project = browser.project(id: browser.hierarchy?.selectedProjectID) ?? browser.projects.first
    guard let project else { return }
    let worktree = project.worktrees.first { $0.id == project.selectedWorktreeID } ?? project.worktrees.first
    store.send(
      .composer(
        .targetSelected(
          worktree.map { .worktree(projectID: project.id, worktreeID: $0.id) } ?? .newWorktree(projectID: project.id))))
  }

  private static func exists(_ target: ComposerFeature.Target, in browser: BrowserFeature.State) -> Bool {
    switch target {
    case .worktree(_, let worktreeID): return browser.worktree(id: worktreeID) != nil
    case .newWorktree(let projectID), .branch(let projectID, _): return browser.project(id: projectID) != nil
    }
  }
}

// MARK: - Title and toolbar

/// The Mac's name with a chevron over the connection status line; a menu
/// to switch Mac, see the connection, reconnect, and reach Settings.
struct HomeTitleMenu: View {
  let store: StoreOf<AppFeature>
  let actions: HomeActions

  var body: some View {
    let connection = store.connection
    Menu {
      if connection.gateways.count > 1 {
        Section("Macs") {
          ForEach(connection.gateways) { gateway in
            Button {
              store.send(.connection(.gatewaySelected(gateway.deviceID)))
            } label: {
              if gateway.deviceID == connection.activeID {
                Label(gateway.displayName, systemImage: "checkmark")
              } else {
                Text(gateway.displayName)
              }
            }
          }
        }
      }
      if connection.health.isPaired {
        Section {
          Button("Connection Details", systemImage: "info.circle", action: actions.openConnectionDetails)
          Button("Reconnect Now", systemImage: "arrow.clockwise") { store.send(.connection(.connectTapped)) }
        }
      }
      Section {
        Button("Settings", systemImage: "gearshape", action: actions.openSettings)
          .accessibilityIdentifier("open-settings")
        Button("Pair New Mac…", systemImage: "plus", action: actions.openPairing)
      }
    } label: {
      VStack(spacing: 1) {
        HStack(spacing: 4) {
          // A principal toolbar item never truncates on its own: a long Mac
          // name spills over the sidebar's leading edge instead. The middle
          // keeps a "(2)" suffix that tells same-named Macs apart.
          Text(connection.activeGateway?.displayName ?? "Codans")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.ink)
            .lineLimit(1)
            .truncationMode(.middle)
          Image(systemName: "chevron.down")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.inkSecondary)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: HomeMetrics.titleMaxWidth)
        if connection.health.isPaired {
          ConnectionStatusLine(health: connection.health)
            .font(.system(size: 12))
        }
      }
      .padding(.horizontal, Theme.Space.xs)
      .contentShape(.rect)
    }
    .accessibilityIdentifier("home-title-menu")
  }
}

/// Agents as a small capsule floating over the bottom of the home list:
/// how many work and how many wait, or how many there are when none is
/// active. A tap opens the agents list, with a light tap of its own.
struct AgentsPill: View {
  struct Counts: Equatable {
    var working: Int
    var blocked: Int
    /// Every agent the Mac reports, idle ones included.
    var total: Int

    /// What the pill says when no agent works or waits.
    var quietTitle: String {
      switch total {
      case 0: return "No agents"
      case 1: return "1 agent"
      default: return "\(total) agents"
      }
    }
  }

  let counts: Counts
  let action: () -> Void

  @State private var taps = 0

  private var working: Int { counts.working }
  private var blocked: Int { counts.blocked }

  var body: some View {
    Button {
      taps += 1
      action()
    } label: {
      HStack(spacing: Theme.Space.xs) {
        if working == 0, blocked == 0 {
          Image(systemName: "sparkles")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.inkSecondary)
            .accessibilityHidden(true)
          Text(counts.quietTitle)
            .foregroundStyle(Color.inkSecondary)
        }
        if working > 0 {
          count(working, "working", color: .working, pulses: true)
        }
        if working > 0, blocked > 0 {
          Text("·").foregroundStyle(Color.inkTertiary)
        }
        if blocked > 0 {
          count(blocked, "blocked", color: .needsInput, pulses: false)
        }
      }
      .font(.system(size: 13, weight: .medium).monospacedDigit())
      .padding(.horizontal, 14)
      .frame(height: 36)
      .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .capsule)
    .sensoryFeedback(.impact(weight: .light), trigger: taps)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Agents")
    .accessibilityValue(
      working == 0 && blocked == 0 ? "\(counts.quietTitle), none active" : "\(working) working, \(blocked) blocked"
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("open-agents")
  }

  private func count(_ value: Int, _ word: String, color: Color, pulses: Bool) -> some View {
    HStack(spacing: 5) {
      StatusDot(color: color, pulses: pulses, size: 6)
      Text("\(value) \(word)").foregroundStyle(Color.ink)
    }
  }
}

/// The detail column before the first snapshot: the connection's progress,
/// and Retry while it waits between attempts.
private struct WorkspaceLoadingView: View {
  let health: ConnectionHealth
  let retry: () -> Void

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      StateView(
        symbol: "desktopcomputer",
        title: health.title,
        message: "Worktrees and terminals from \(health.macName ?? "your Mac") show up here once connected.",
        status: status(now: context.date),
        primary: health.recovery == .retry ? .init("Retry now", identifier: "connection-retry", perform: retry) : nil)
    }
    .background(Color.surface)
    .accessibilityIdentifier("workspace-loading")
  }

  private func status(now: Date) -> String? {
    guard case .reconnecting(let attempt, let at) = health.phase else { return nil }
    let seconds = max(0, Int(at.timeIntervalSince(now).rounded(.up)))
    return seconds > 0 ? "Attempt \(attempt) · next try in \(seconds)s" : "Trying now…"
  }
}

/// Shown over the text snapshot for a Mac too old to stream terminals.
private struct LiveTerminalUnavailableNotice: View {
  var body: some View {
    InlineBanner(
      color: .offline,
      title: "Update Codans on your Mac",
      detail: { Text("For a live terminal. Showing text snapshots until then.") }
    )
    .padding(.horizontal, Theme.Space.sm)
    .padding(.vertical, Theme.Space.xs)
    .background(Color.surface)
    .accessibilityIdentifier("live-terminal-unavailable")
  }
}

extension View {
  /// The New Agent page, presented as a sheet over the workspace.
  func composerPresentation<Content: View>(
    isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    sheet(isPresented: isPresented) {
      content()
        .presentationSizing(.form)
        .presentationDragIndicator(.hidden)
    }
  }
}
