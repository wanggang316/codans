import CodansCore
import CodansIPC
import ComposableArchitecture
import SwiftUI

/// The detail column for a Mac that streams terminals (protocol minor 2):
/// the selected pane's live terminal under a header that names the
/// worktree and its agent's state. The header's menu button opens a sheet
/// listing the worktree's tabs, each tab's split panes in split order —
/// how splits reach a phone — and the tab and pane actions. In regular
/// width the tab's real split layout is shown instead, one stream per
/// visible pane.
///
/// Picking a pane here is local to the phone: it never moves the Mac's
/// focus.
struct TerminalDetailView: View {
  let store: StoreOf<AppFeature>
  @Binding var selectedPaneID: String?
  /// Opens the composer on the worktree on screen.
  var newAgent: () -> Void = {}

  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var cache = TerminalStoreCache()
  @State private var transcripts = TranscriptStoreCache()
  /// Whether an agent pane opens as its conversation or as its terminal;
  /// the toolbar switches it for every pane.
  @AppStorage("agentPaneShowsChat") private var prefersChat = true
  @State private var keyboard = TerminalKeyboardState()
  @State private var isNavigatorOpen = false
  /// What the navigator sheet was asked to do, run once it has closed.
  @State private var afterNavigator: (() -> Void)?
  /// A tab or pane just created on the Mac that the hierarchy has not
  /// listed yet.
  @State private var pending: TerminalStreamFeature.Navigation?
  @State private var isRenaming = false
  @State private var renameText = ""
  @State private var closeConfirmation: CloseTarget?
  /// The Mac's terminal colours; reading them here redraws on a change.
  private var terminalTheme: TerminalTheme { TerminalThemeStore.shared.theme }

  private enum CloseTarget: Identifiable {
    case pane
    case tab

    var id: Self { self }
  }

  private var location: PaneLocation? {
    selectedPaneID.flatMap(store.browser.location(ofPane:))
  }

  /// Streams attach only once the session is live (the snapshot arrived),
  /// and drop to their reconnecting state as soon as it is not.
  private var isConnected: Bool { store.connection.isLive }
  private var permission: IPC.RemotePermission { store.connection.terminalPermission }
  /// Whether the Mac gives this device terminal seats (protocol minor 4).
  private var supportsSeats: Bool { store.connection.session?.supportsSeats ?? false }
  private var isSplitLayout: Bool { sizeClass == .regular }

  var body: some View {
    Group {
      if let location {
        content(location)
      } else {
        StateView(symbol: "terminal", title: "Choose a pane")
      }
    }
    .onChange(of: store.browser.hierarchy) { _, _ in resolvePending() }
    .onChange(of: isConnected) { _, connected in
      for pane in cache.all { pane.send(.connectionChanged(connected)) }
      for transcript in transcripts.all { transcript.send(.connectionChanged(connected)) }
    }
    .onChange(of: permission) { _, permission in
      for pane in cache.all { pane.send(.permissionChanged(permission)) }
    }
    .onChange(of: supportsSeats) { _, supports in
      for pane in cache.all { pane.send(.seatSupportChanged(supports)) }
    }
  }

  @ViewBuilder
  private func content(_ location: PaneLocation) -> some View {
    let focused = paneStore(location.pane.id, location: location)
    let transcript = transcriptStore(location)
    let offersChat = transcript?.offersChat == true
    Group {
      if isSplitLayout, let layout = location.tab.layout, location.tab.panes.count > 1 {
        VStack(spacing: 0) {
          splitLayout(layout, location: location)
          if focused.isInteractive {
            // One key bar under the whole layout: a narrow split pane has
            // no room for it, and only the focused pane takes keys.
            TerminalInputChrome(
              store: focused,
              agent: location.pane.agent,
              agentStatus: agentStatus(ofPane: location.pane.id),
              keyboard: keyboard,
              onShortcut: { handle($0, location: location, focused: focused) }
            )
            .id(location.pane.id)
          } else {
            TerminalViewOnlyBar()
          }
        }
      } else {
        VStack(spacing: 0) {
          PaneStrip(
            location: location,
            agent: store.agents.kind(ofPane: location.pane.id),
            isFitted: focused.holdsPaneSize,
            onSwipe: { offset in select(TerminalLayout.pane(offset, from: location.pane.id, in: location.tab)) },
            onTap: { isNavigatorOpen = true }
          )
          TerminalPaneView(
            store: focused,
            agent: location.pane.agent,
            agentStatus: agentStatus(ofPane: location.pane.id),
            keyboard: keyboard,
            onShortcut: { handle($0, location: location, focused: focused) },
            onCloseRequested: { closeConfirmation = .pane },
            connectionStatus: store.connection.health.title,
            macName: store.connection.health.macName,
            chat: offersChat && prefersChat ? transcript : nil
          )
          .id(location.pane.id)
          // Attached whether or not the chat is shown: its first frame
          // says whether the pane has a conversation at all.
          .task(id: transcript?.paneID) { transcript?.send(.task) }
          .themeAnimation(offersChat && prefersChat)
        }
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        WorktreeTitle(location: location, agents: store.agents) { isNavigatorOpen = true }
      }
      if offersChat {
        ToolbarItem(placement: .topBarTrailing) {
          Button(
            prefersChat ? "Show Terminal" : "Show Conversation",
            systemImage: prefersChat ? "terminal" : "bubble.left.and.text.bubble.right"
          ) {
            prefersChat.toggle()
          }
          .accessibilityIdentifier("transcript-toggle")
        }
      }
      ToolbarItem(placement: .primaryAction) {
        TerminalNavigatorButton { isNavigatorOpen = true }
      }
    }
    .sheet(isPresented: $isNavigatorOpen, onDismiss: runAfterNavigator) {
      NavigationStack {
        TerminalNavigatorSheet(
          location: location,
          agents: store.agents,
          canManage: permission == .interactive && isConnected,
          select: { selectedPaneID = $0 },
          newTab: { focused.send(.newTabTapped(cwd: location.pane.cwd)) },
          newAgent: {
            // The composer's field takes the keyboard; the terminal's input
            // view would otherwise claim it back on its next update.
            keyboard.isFocused = false
            newAgent()
          },
          split: { focused.send(.splitTapped($0)) },
          rename: {
            renameText = location.tab.title ?? ""
            isRenaming = true
          },
          openOnMac: { focused.send(.openOnMacTapped) },
          sizing: focused.typesThroughSeat ? (focused.holdsPaneSize ? .fitted : .mac) : nil,
          fitToDevice: { focused.send(.fitToDeviceTapped) },
          giveSizeBack: { focused.send(.giveSizeBackTapped) },
          close: { closeConfirmation = $0 == .tab ? .tab : .pane },
          dismissThen: { action in
            afterNavigator = action
            isNavigatorOpen = false
          }
        )
      }
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
    .alert("Rename Tab", isPresented: $isRenaming) {
      TextField("Tab name", text: $renameText)
      Button("Rename") { focused.send(.renameTabSubmitted(renameText)) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Leave it empty to show the terminal's own title.")
    }
    // An action sheet on iPhone. In regular width it would be a popover
    // with nothing to point at (it comes from the sheet), so an alert.
    .confirmationDialog(
      closeTitle,
      isPresented: closeBinding(when: !isSplitLayout),
      titleVisibility: .visible,
      presenting: closeConfirmation
    ) { target in
      closeActions(target, focused: focused)
    } message: { target in
      closeMessage(target, location: location)
    }
    .alert(
      closeTitle,
      isPresented: closeBinding(when: isSplitLayout),
      presenting: closeConfirmation
    ) { target in
      closeActions(target, focused: focused)
    } message: { target in
      closeMessage(target, location: location)
    }
    .onChange(of: focused.navigation) { _, navigation in
      guard let navigation else { return }
      focused.send(.navigationHandled)
      navigate(navigation, from: location)
    }
    .onChange(of: streamedPaneIDs(location)) { _, ids in
      cache.retain(only: ids)
      transcripts.retain(only: ids)
    }
    .onAppear { cache.retain(only: streamedPaneIDs(location)) }
  }

  private func runAfterNavigator() {
    let action = afterNavigator
    afterNavigator = nil
    action?()
  }

  // MARK: - Close confirmation

  private var closeTitle: String {
    closeConfirmation == .tab ? "Close this tab?" : "Close this pane?"
  }

  private func closeBinding(when shown: Bool) -> Binding<Bool> {
    Binding(
      get: { shown && closeConfirmation != nil },
      set: { if !$0 { closeConfirmation = nil } }
    )
  }

  @ViewBuilder
  private func closeActions(_ target: CloseTarget, focused: StoreOf<TerminalStreamFeature>) -> some View {
    switch target {
    case .pane:
      Button("Close Pane", role: .destructive) { focused.send(.closePaneConfirmed) }
    case .tab:
      Button("Close Tab", role: .destructive) { focused.send(.closeTabConfirmed) }
    }
    Button("Cancel", role: .cancel) {}
  }

  private func closeMessage(_ target: CloseTarget, location: PaneLocation) -> Text {
    switch target {
    case .pane:
      Text("This ends the process running in the pane on your Mac.")
    case .tab:
      Text("This ends the processes in all \(location.tab.panes.count) panes of the tab on your Mac.")
    }
  }

  // MARK: - iPad split layout

  private func splitLayout(_ layout: IPC.SplitLayoutNode, location: PaneLocation) -> some View {
    let streamed = streamedPaneIDs(location)
    return SplitLayoutView(node: layout) { paneID in
      let pane = location.tab.panes.first { $0.id == paneID }
      let isFocused = paneID == location.pane.id
      // A tap focuses the pane on the phone; to VoiceOver it stays a
      // terminal, with "Focus Pane" as its action.
      // swiftlint:disable:next accessibility_trait_for_button
      Group {
        if streamed.contains(paneID), let pane {
          let paneLocation = PaneLocation(
            project: location.project, worktree: location.worktree, tab: location.tab, pane: pane)
          let paneStore = self.paneStore(paneID, location: paneLocation)
          TerminalPaneView(
            store: paneStore,
            agent: pane.agent,
            keyboard: isFocused ? keyboard : nil,
            showsInputChrome: false,
            onCloseRequested: {
              selectedPaneID = paneID
              closeConfirmation = .pane
            },
            connectionStatus: store.connection.health.title,
            macName: store.connection.health.macName
          )
        } else {
          PanePlaceholder(title: pane.map(Self.title) ?? "Pane")
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 2)
          .strokeBorder(
            terminalTheme.foreground.color.opacity(isFocused ? 0.85 : 0.08), lineWidth: isFocused ? 2 : 1
          )
          .allowsHitTesting(false)
      }
      .simultaneousGesture(TapGesture().onEnded { if !isFocused { selectedPaneID = paneID } })
      .accessibilityAction(named: "Focus Pane") { selectedPaneID = paneID }
    }
    // Not into the safe area: the navigation bar above keeps the app's
    // appearance.
    .background(terminalTheme.gap.color, ignoresSafeAreaEdges: [])
  }

  // MARK: - Stores

  private func paneStore(_ paneID: String, location: PaneLocation) -> StoreOf<TerminalStreamFeature> {
    let paneStore = cache.store(
      for: paneID, permission: permission, isConnected: isConnected, supportsSeats: supportsSeats)
    let locator = PaneLocator(
      projectID: location.project.id, worktreeID: location.worktree.id, tabID: location.tab.id, paneID: paneID)
    if paneStore.location != locator {
      // Deferred: sending during a view update would mutate observed state
      // mid-render.
      Task { @MainActor in paneStore.send(.locationChanged(locator)) }
    }
    return paneStore
  }

  /// The conversation of the pane on screen, for a pane whose agent keeps
  /// a record the Mac can read (protocol minor 5). One pane at a time: a
  /// split layout shows terminals.
  private func transcriptStore(_ location: PaneLocation) -> StoreOf<TranscriptFeature>? {
    let paneID = location.pane.id
    guard location.pane.agent == AgentKind.claudeCode.rawValue,
      !(isSplitLayout && location.tab.layout != nil && location.tab.panes.count > 1),
      // While reconnecting there is no session to ask: keep what is shown.
      store.connection.session?.supportsTranscripts ?? transcripts.has(paneID)
    else { return nil }
    return transcripts.store(for: paneID, isConnected: isConnected)
  }

  private func agentStatus(ofPane paneID: String) -> TerminalAgentStatus? {
    store.agents.entries[paneID].map {
      TerminalAgentStatus(name: $0.agentName, kind: AgentGroup.Kind(state: $0.state))
    }
  }

  private func streamedPaneIDs(_ location: PaneLocation) -> Set<String> {
    guard isSplitLayout, location.tab.layout != nil, location.tab.panes.count > 1 else {
      return [location.pane.id]
    }
    return TerminalLayout.streamedPaneIDs(in: location.tab, focused: location.pane.id)
  }

  // MARK: - Navigation

  private func select(_ paneID: String?) {
    guard let paneID else { return }
    selectedPaneID = paneID
  }

  private func handle(
    _ shortcut: TerminalHardwareShortcut, location: PaneLocation, focused: StoreOf<TerminalStreamFeature>
  ) {
    switch shortcut {
    case .previousPane: select(TerminalLayout.pane(-1, from: location.pane.id, in: location.tab))
    case .nextPane: select(TerminalLayout.pane(1, from: location.pane.id, in: location.tab))
    case .tab(let number):
      let tabs = location.worktree.tabs
      guard tabs.indices.contains(number - 1) else { return }
      select(TerminalLayout.landingPane(in: tabs[number - 1]))
    case .newTab: focused.send(.newTabTapped(cwd: location.pane.cwd))
    case .splitRight: focused.send(.splitTapped(.right))
    case .splitDown: focused.send(.splitTapped(.down))
    case .zoomIn, .zoomOut, .clear: break
    }
  }

  private func navigate(_ navigation: TerminalStreamFeature.Navigation, from location: PaneLocation) {
    switch navigation {
    case .paneClosed:
      selectedPaneID = TerminalLayout.paneAfterClosing(location.pane.id, in: location.worktree)
    case .showPane:
      pending = navigation
      resolvePending()
    }
  }

  private func resolvePending() {
    guard let pending, let worktree = location?.worktree else { return }
    switch pending {
    case .showPane(let paneID):
      guard worktree.tabs.contains(where: { $0.panes.contains { $0.id == paneID } }) else { return }
      selectedPaneID = paneID
    case .paneClosed:
      break
    }
    self.pending = nil
  }

  static func title(_ pane: IPC.PaneSummary) -> String {
    pane.title ?? pane.handle ?? "Pane"
  }
}

// MARK: - Pane strip

/// Where the terminal on screen sits in the worktree: its tab, and in a
/// split tab its pane with "2/3". One line that drops its second part
/// rather than truncating both. Swiping it moves to the neighbouring split
/// pane; a tap opens the navigator sheet.
private struct PaneStrip: View {
  let location: PaneLocation
  let agent: AgentGroup.Kind?
  /// The pane is laid out for this device's screen.
  var isFitted = false
  let onSwipe: (Int) -> Void
  let onTap: () -> Void

  private var isSplit: Bool { location.tab.panes.count > 1 }
  private var tabTitle: String { location.tab.title ?? location.tab.handle ?? "Tab" }

  /// The pane's own name in a split tab, when it says more than the
  /// tab's; else the working directory.
  private var detail: (text: String, isPath: Bool)? {
    let paneTitle = TerminalDetailView.title(location.pane)
    if isSplit, paneTitle != tabTitle { return (text: paneTitle, isPath: false) }
    return TerminalLayout.displayPath(location.pane.cwd).map { (text: $0, isPath: true) }
  }

  var body: some View {
    HStack(spacing: 8) {
      if let agent, agent != .idle {
        StatusDot(color: agent.color, pulses: agent == .working, size: 7)
          .frame(width: 14)
      } else {
        Image(systemName: "terminal")
          .accessibilityHidden(true)
          .font(.system(size: 12))
          .foregroundStyle(Color.inkSecondary)
          .frame(width: 14)
      }
      // Both parts whole, or the tab alone: never two clipped halves.
      Group {
        if let detail {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
              title
              Text(detail.text)
                .font(.system(size: 12, design: detail.isPath ? .monospaced : .default))
                .foregroundStyle(Color.inkSecondary)
                .lineLimit(1)
            }
            title
          }
        } else {
          title
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if isFitted {
        Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Color.inkSecondary)
          .accessibilityLabel("Sized for this device")
      }
      if isSplit {
        paneCounter
      }
    }
    .padding(.horizontal, Theme.Space.md)
    .padding(.vertical, 6)
    // A minimum, not a fixed height, so larger text sizes are not clipped.
    .frame(minHeight: 32)
    .frame(maxWidth: .infinity)
    .background(Color.surface)
    .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
    .contentShape(.rect)
    .onTapGesture(perform: onTap)
    .gesture(
      DragGesture(minimumDistance: 20).onEnded { value in
        guard abs(value.translation.width) > abs(value.translation.height) else { return }
        onSwipe(value.translation.width < 0 ? 1 : -1)
      }
    )
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityHint("Shows tabs and panes")
    .accessibilityIdentifier("pane-strip")
    .accessibilityAction(named: "Next Pane") { onSwipe(1) }
    .accessibilityAction(named: "Previous Pane") { onSwipe(-1) }
  }

  private var title: some View {
    Text(tabTitle)
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Color.ink)
      .lineLimit(1)
      // The middle: a shell title keeps its user@host and the end of its
      // path.
      .truncationMode(.middle)
  }

  /// "2/3" between swipe arrows: which split pane this is.
  private var paneCounter: some View {
    let ordered = TerminalLayout.orderedPaneIDs(in: location.tab)
    let current = (ordered.firstIndex(of: location.pane.id) ?? 0) + 1
    return HStack(spacing: 4) {
      Image(systemName: "chevron.left.chevron.right")
        .accessibilityHidden(true)
        .font(.system(size: 9, weight: .bold))
      Text("\(current)/\(ordered.count)")
        .font(.system(size: 11, weight: .semibold))
        .monospacedDigit()
    }
    .foregroundStyle(Color.inkSecondary)
    .padding(.horizontal, 7)
    .padding(.vertical, 2.5)
    .background(Color.surfaceMuted, in: .capsule)
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Pane \(current) of \(ordered.count)")
  }
}

/// A split pane beyond the iPad's live-stream limit.
private struct PanePlaceholder: View {
  let title: String
  private var theme: TerminalTheme { TerminalThemeStore.shared.theme }

  var body: some View {
    VStack(spacing: 6) {
      Image(systemName: "terminal")
        .accessibilityHidden(true)
        .font(.title3)
      Text(title)
        .font(.footnote.weight(.semibold))
      Text("Tap to show")
        .font(.caption)
        .foregroundStyle(theme.foreground.color.opacity(0.5))
    }
    .foregroundStyle(theme.foreground.color.opacity(0.75))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.background.color)
  }
}

/// A tab's split tree drawn with the Mac's proportions.
private struct SplitLayoutView<Leaf: View>: View {
  let node: IPC.SplitLayoutNode
  @ViewBuilder let leaf: (String) -> Leaf

  var body: some View {
    switch node {
    case .leaf(let paneID):
      leaf(paneID)
    case .split(let direction, let ratio, let left, let right):
      GeometryReader { geometry in
        let share = min(max(ratio, 0.1), 0.9)
        if direction == .horizontal {
          HStack(spacing: 2) {
            SplitLayoutView(node: left, leaf: leaf).frame(width: (geometry.size.width - 2) * share)
            SplitLayoutView(node: right, leaf: leaf)
          }
        } else {
          VStack(spacing: 2) {
            SplitLayoutView(node: left, leaf: leaf).frame(height: (geometry.size.height - 2) * share)
            SplitLayoutView(node: right, leaf: leaf)
          }
        }
      }
    }
  }
}
