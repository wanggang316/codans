import CodansIPC
import ComposableArchitecture
import SwiftUI
import UIKit

enum HomeMetrics {
  /// The glyph column every row starts with; names line up after it.
  static let glyphWidth: CGFloat = 22
  static let rowLeading: CGFloat = 20
  /// Room for the title between the iPad sidebar's toolbar buttons.
  static let titleMaxWidth: CGFloat = 200
}

/// The worktree an Archive confirmation is for.
private struct ArchiveTarget: Equatable {
  let projectID: String
  let worktreeID: String
  let name: String
}

/// The worktree a Rename alert is for.
private struct RenameTarget: Equatable {
  let projectID: String
  let worktreeID: String
}

/// The Mac's sidebar on the phone: the Mac's category filters over projects
/// that fold, each with its worktrees in the Mac's order and what the Mac's
/// rows say about them (main checkout, pin, Pull Request, uncommitted lines,
/// unread, agents). Skeleton rows until the first data arrives. The list
/// runs to the bottom of the screen; Search, the agents pill and the
/// connection notice float over it (D78).
struct HomeList: View {
  let store: StoreOf<AppFeature>
  @Binding var selectedWorktreeID: String?
  /// Whether the list sits beside its detail. Decided by the split view's
  /// size class: the sidebar column itself always reports compact.
  let showsSelection: Bool
  let actions: HomeActions
  let newAgent: (ComposerFeature.Target) -> Void
  let newTerminal: (_ projectID: String, _ worktreeID: String) -> Void

  @State private var query = ""
  @State private var isSearchOpen = false
  @State private var filter = HomeFilter.all
  @AppStorage("home.collapsedProjects") private var collapsed = CollapsedProjects()
  /// The worktree whose label is being edited, and the text so far.
  @State private var renaming: RenameTarget?
  @State private var newName = ""
  /// The worktree an Archive confirmation is for.
  @State private var archiving: ArchiveTarget?

  private var health: ConnectionHealth { store.connection.health }
  private var canCompose: Bool { store.connection.terminalPermission == .interactive }
  private var canOpenTerminal: Bool { canCompose && store.connection.supportsLiveTerminal && health.isLive }
  private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

  var body: some View {
    let projects = store.browser.projects
    let sections = HomeOutline.sections(projects: projects, filter: filter, query: query)
    List(selection: $selectedWorktreeID) {
      if store.browser.hierarchy == nil {
        skeleton
      } else if !projects.isEmpty {
        let offered = HomeOutline.offeredFilters(projects: projects, selected: filter)
        if offered.count > 1 {
          HomeFilterBar(filters: offered, selection: $filter)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .homeRow()
        }
        ForEach(sections) { section in
          sectionRows(section)
        }
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.immediately)
    // No background: rows scroll on under the floating controls, and the
    // inset lets the last row come to rest above them.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if store.browser.hierarchy != nil {
        HomeBottomBar(
          query: $query,
          isSearchOpen: $isSearchOpen,
          offersSearch: !projects.isEmpty,
          agents: .init(
            working: store.agents.workingCount, blocked: store.agents.needsInputCount,
            total: store.agents.entries.count),
          openAgents: actions.openAgents
        )
      }
    }
    // Floating, so a connection that comes and goes does not move the rows.
    // Beside a detail column the notice sits over the detail instead, so it
    // shows once.
    .overlay(alignment: .top) {
      if !showsSelection, store.browser.hierarchy != nil {
        ConnectionFloatingNotice(
          health: health,
          retry: { store.send(.connection(.connectTapped)) },
          pairAgain: actions.openPairing
        )
      }
    }
    .alert("Rename Worktree", isPresented: isRenaming, presenting: renaming) { target in
      TextField("Name", text: $newName)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      Button("Cancel", role: .cancel) {}
      Button("Rename") {
        store.send(
          .browser(.worktreeRenamed(projectID: target.projectID, worktreeID: target.worktreeID, name: newName)))
      }
    } message: { _ in
      Text("Changes the name in the list on the Mac and here. The branch and the folder stay.")
    }
    .confirmationDialog(
      "Archive \(archiving?.name ?? "Worktree")?",
      isPresented: Binding(get: { archiving != nil }, set: { if !$0 { archiving = nil } }),
      titleVisibility: .visible, presenting: archiving
    ) { target in
      Button("Archive", role: .destructive) {
        store.send(
          .browser(.worktreeArchiveConfirmed(projectID: target.projectID, worktreeID: target.worktreeID)))
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(
        "Its terminals and agents stop, and it leaves the list. The folder and the branch stay. "
          + "Restore it on the Mac.")
    }
    .alert(
      "The Mac did not make the change",
      isPresented: Binding(
        get: { store.browser.rowActionFailure != nil },
        set: { if !$0 { store.send(.browser(.rowActionFailureDismissed)) } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(store.browser.rowActionFailure ?? "")
    }
    .background(Color.surface)
    .overlay {
      if let hierarchy = store.browser.hierarchy {
        if hierarchy.projects.isEmpty {
          StateView(
            symbol: "folder",
            title: "No projects yet",
            message: "Projects you add in Codans on your Mac show up here.")
        } else if sections.isEmpty {
          StateView(
            symbol: "magnifyingglass",
            title: "No matches",
            message: isSearching ? "Nothing on your Mac matches “\(query)”." : "Nothing matches this filter right now."
          )
        }
      }
    }
    .themeAnimation(health.isLive)
    .themeAnimation(store.browser.hierarchy == nil)
    .themeAnimation(collapsed)
    .themeAnimation(filter)
  }

  // MARK: - Rows

  @ViewBuilder
  private func sectionRows(_ section: HomeSection) -> some View {
    let project = section.project
    // A search or a live filter lists matches: folding them away would hide
    // what was asked for.
    let isExpanded = isSearching || filter.matchesWorktrees || !collapsed.contains(project.id)
    Section {
      if let row = section.rowWorktree {
        // A folder: the project's row is its terminal.
        ProjectHeaderRow(
          project: project, disclosure: nil, summary: rowAccessories(row), canCompose: canCompose,
          newAgent: { newAgent(.worktree(projectID: project.id, worktreeID: row.id)) }
        )
        .tag(row.id)
        .opacity(health.isLive ? 1 : 0.5)
        .contextMenu { worktreeMenu(row, in: project) }
        .listRowInsets(HomeRowInsets.project)
        .listRowSeparator(.hidden)
        .listRowBackground(rowBackground(row.id))
      } else {
        ProjectHeaderRow(
          project: project,
          disclosure: .init(isExpanded: isExpanded) { collapsed.toggle(project.id) },
          summary: isExpanded ? .init() : rollup(section),
          canCompose: canCompose,
          newAgent: { newAgent(.newWorktree(projectID: project.id)) }
        )
        .contextMenu { projectMenu(project, isExpanded: isExpanded) }
        .listRowInsets(HomeRowInsets.project)
        .homeRow()
      }
      if isExpanded {
        ForEach(section.worktrees, id: \.id) { worktree in
          WorktreeRow(
            worktree: worktree, accessories: rowAccessories(worktree), isStale: !health.isLive,
            isArchiving: store.browser.archivingWorktrees.contains(worktree.id)
          )
          .tag(worktree.id)
          .contextMenu { worktreeMenu(worktree, in: project) }
          .listRowInsets(HomeRowInsets.worktree)
          .listRowSeparator(.hidden)
          .listRowBackground(rowBackground(worktree.id))
        }
      }
    }
  }

  private func rowAccessories(_ worktree: IPC.WorktreeSummary) -> HomeRowAccessories {
    HomeRowAccessories(
      agents: store.agents.summary(forWorktree: worktree.id).flatMap { $0.kind == .idle ? nil : $0 },
      hasUnread: worktree.hasUnread == true)
  }

  /// What a folded project still says: its most urgent agents and whether
  /// anything in it is unread.
  private func rollup(_ section: HomeSection) -> HomeRowAccessories {
    let ids = Set(section.allWorktrees.map(\.id))
    let agents = AgentSummary(store.agents.entries.values.filter { ids.contains($0.worktreeID) })
    return HomeRowAccessories(
      agents: agents.flatMap { $0.kind == .idle ? nil : $0 },
      hasUnread: section.allWorktrees.contains { $0.hasUnread == true })
  }

  @ViewBuilder
  private func worktreeMenu(_ worktree: IPC.WorktreeSummary, in project: IPC.ProjectSummary) -> some View {
    if canOpenTerminal {
      Button("New Terminal", systemImage: "terminal") { newTerminal(project.id, worktree.id) }
    }
    if canCompose {
      Button("New Agent…", systemImage: "square.and.pencil") {
        newAgent(.worktree(projectID: project.id, worktreeID: worktree.id))
      }
    }
    if let branch = worktree.branch {
      Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = branch }
    }
    // The list's own edits (D77): a device that may type, on a live link.
    if canCompose, health.isLive {
      Divider()
      // A repository's main checkout always leads its project: no pin.
      if project.isWorkspace == true || worktree.isMain != true {
        Button(worktree.isPinned ? "Unpin" : "Pin", systemImage: worktree.isPinned ? "pin.slash" : "pin") {
          store.send(
            .browser(.worktreePinSet(projectID: project.id, worktreeID: worktree.id, pinned: !worktree.isPinned)))
        }
      }
      Button("Rename…", systemImage: "pencil") {
        newName = worktree.name
        renaming = RenameTarget(projectID: project.id, worktreeID: worktree.id)
      }
      // Archive (D79) is for a linked worktree of a repository, as on the
      // Mac. A Mac that does not say which checkout is main gets no offer.
      if project.isWorkspace == false, worktree.isMain == false, project.rowWorktreeID != worktree.id {
        Button("Archive…", systemImage: "archivebox", role: .destructive) {
          archiving = ArchiveTarget(projectID: project.id, worktreeID: worktree.id, name: worktree.name)
        }
      }
    }
  }

  private var isRenaming: Binding<Bool> {
    Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
  }

  @ViewBuilder
  private func projectMenu(_ project: IPC.ProjectSummary, isExpanded: Bool) -> some View {
    if canCompose {
      Button("New Agent in New Worktree…", systemImage: "square.and.pencil") {
        newAgent(.newWorktree(projectID: project.id))
      }
    }
    if !isSearching, !filter.matchesWorktrees {
      Button(isExpanded ? "Collapse" : "Expand", systemImage: isExpanded ? "chevron.up" : "chevron.down") {
        collapsed.toggle(project.id)
      }
    }
  }

  /// A soft rounded fill for the sidebar's selection instead of the
  /// system's solid accent bar; compact width has no persistent selection.
  @ViewBuilder
  private func rowBackground(_ id: String) -> some View {
    if showsSelection, selectedWorktreeID == id {
      RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        .fill(Color.surfaceMuted)
        .padding(.horizontal, Theme.Space.xs)
    } else {
      Color.clear
    }
  }

  @ViewBuilder
  private var skeleton: some View {
    Section {
      HStack(spacing: Theme.Space.sm) {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(Color.surfaceMuted)
          .frame(width: HomeMetrics.glyphWidth, height: 18)
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(Color.surfaceMuted)
          .frame(width: 96, height: 14)
      }
      .listRowInsets(EdgeInsets(top: 18, leading: HomeMetrics.rowLeading, bottom: 8, trailing: 16))
      .homeRow()
      ForEach(0..<4, id: \.self) { index in
        SkeletonRow(variant: [0.1, 0.8, 0.4, 0.65][index])
          .padding(.leading, HomeMetrics.glyphWidth + Theme.Space.sm)
          .padding(.vertical, 6)
          .listRowInsets(HomeRowInsets.worktree)
          .homeRow()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(health.title)
    .accessibilityIdentifier("home-skeleton")
  }
}

private enum HomeRowInsets {
  static let project = EdgeInsets(top: 10, leading: HomeMetrics.rowLeading, bottom: 0, trailing: 8)
  static let worktree = EdgeInsets(top: 0, leading: HomeMetrics.rowLeading, bottom: 0, trailing: 16)
}

extension View {
  /// A list row that is furniture, not a destination.
  fileprivate func homeRow() -> some View {
    listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .selectionDisabled()
  }
}

/// What a row reports beside its name.
struct HomeRowAccessories: Equatable {
  /// The most urgent agents, when any is busy or waiting.
  var agents: AgentSummary?
  var hasUnread = false
}

// MARK: - Search and filters

/// The controls that float over the bottom of the home list: Search at the
/// leading edge and the agents pill in the middle. Search opens into a field
/// in their place, which the keyboard lifts with it.
private struct HomeBottomBar: View {
  @Binding var query: String
  @Binding var isSearchOpen: Bool
  let offersSearch: Bool
  let agents: AgentsPill.Counts
  let openAgents: () -> Void

  @FocusState private var isFocused: Bool

  var body: some View {
    ZStack {
      if isSearchOpen {
        searchField
          .transition(.opacity)
      } else {
        AgentsPill(counts: agents, action: openAgents)
        if offersSearch {
          searchButton
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, Theme.Space.xs)
    .frame(maxWidth: .infinity)
    .themeAnimation(isSearchOpen)
    .onChange(of: offersSearch) { _, offers in
      if !offers { close() }
    }
  }

  private var searchButton: some View {
    Button {
      isSearchOpen = true
    } label: {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(Color.ink)
        .frame(width: 44, height: 44)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .circle)
    .accessibilityLabel("Search")
    .accessibilityIdentifier("home-search-button")
  }

  private var searchField: some View {
    HStack(spacing: Theme.Space.xs) {
      HStack(spacing: Theme.Space.xs) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(Color.inkSecondary)
          .accessibilityHidden(true)
        TextField("Search", text: $query)
          .font(.system(size: 17))
          .foregroundStyle(Color.ink)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.search)
          .focused($isFocused)
          .accessibilityIdentifier("home-search")
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 16))
              .foregroundStyle(Color.inkTertiary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear Search")
        }
      }
      .padding(.horizontal, 14)
      .frame(height: 44)
      .glassEffect(.regular, in: .capsule)
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(Color.ink)
          .frame(width: 44, height: 44)
          .contentShape(.circle)
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: .circle)
      .accessibilityLabel("Close Search")
      .accessibilityIdentifier("home-search-close")
    }
    .onAppear { isFocused = true }
  }

  /// Closing also drops the query: no hidden filter stays on the list.
  private func close() {
    query = ""
    isFocused = false
    isSearchOpen = false
  }
}

/// The Mac sidebar's category filters as a row of capsules.
private struct HomeFilterBar: View {
  let filters: [HomeFilter]
  @Binding var selection: HomeFilter

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: Theme.Space.xs) {
        ForEach(filters, id: \.self) { filter in
          let isSelected = filter == selection
          Button {
            selection = filter
          } label: {
            HStack(spacing: 5) {
              Image(systemName: filter.symbol)
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
              Text(filter.title)
                .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(isSelected ? Color.onInk : Color.ink)
            .padding(.horizontal, Theme.Space.sm)
            .frame(height: 32)
            .background(isSelected ? Color.ink : Color.surfaceElevated, in: .capsule)
            .contentShape(.capsule)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isSelected ? .isSelected : [])
          .accessibilityIdentifier("home-filter-\(filter.rawValue)")
        }
      }
      .padding(.horizontal, 16)
    }
    .scrollIndicators(.hidden)
  }
}

// MARK: - Project row

private struct ProjectHeaderRow: View {
  struct Disclosure {
    let isExpanded: Bool
    let toggle: () -> Void
  }

  let project: IPC.ProjectSummary
  /// Nil for a project whose row is itself a destination.
  let disclosure: Disclosure?
  let summary: HomeRowAccessories
  let canCompose: Bool
  let newAgent: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      if let disclosure {
        Button(action: disclosure.toggle) { label }
          .buttonStyle(.plain)
          .accessibilityValue(disclosure.isExpanded ? "Expanded" : "Collapsed")
          .accessibilityHint(disclosure.isExpanded ? "Collapses the project" : "Expands the project")
          .accessibilityIdentifier("project-header")
      } else {
        label
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("project-row")
      }
      if canCompose {
        Button(action: newAgent) {
          Image(systemName: "square.and.pencil")
            .font(.system(size: 17, weight: .regular))
            .foregroundStyle(Color.inkSecondary)
            .frame(width: 40, height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New Agent in \(project.name)")
        .accessibilityIdentifier("project-new-agent")
      }
    }
    .frame(minHeight: 40)
  }

  private var label: some View {
    HStack(spacing: Theme.Space.sm) {
      Image(systemName: project.glyphSymbol)
        .font(.system(size: 17, weight: .regular))
        .foregroundStyle(project.glyphTint ?? Color.ink)
        .frame(width: HomeMetrics.glyphWidth)
        .accessibilityHidden(true)
      Text(project.name)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Color.ink)
        .lineLimit(1)
      if project.isRemote {
        Image(systemName: ProjectMark.remoteSymbol)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.inkSecondary)
          .accessibilityLabel("Remote")
      }
      if let disclosure {
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.inkTertiary)
          .rotationEffect(.degrees(disclosure.isExpanded ? 90 : 0))
          .accessibilityHidden(true)
      }
      Spacer(minLength: Theme.Space.xs)
      if summary.hasUnread {
        UnreadMark()
      }
      if let agents = summary.agents {
        AgentChip(kind: agents.kind, count: agents.count)
      }
    }
    .frame(maxHeight: .infinity)
    .contentShape(.rect)
  }
}

// MARK: - Worktree row

private struct WorktreeRow: View {
  let worktree: IPC.WorktreeSummary
  let accessories: HomeRowAccessories
  let isStale: Bool
  var isArchiving = false

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      WorktreeGlyph(worktree: worktree, hasUnread: accessories.hasUnread)
        .frame(width: HomeMetrics.glyphWidth)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 5) {
          Text(worktree.name)
            .font(.system(size: 17, weight: .regular))
            .foregroundStyle(Color.ink)
            .lineLimit(1)
          if worktree.isPinned, worktree.isMain != true {
            Image(systemName: "pin.fill")
              .font(.system(size: 10))
              .foregroundStyle(Color.needsInput)
              .accessibilityLabel("Pinned")
          }
        }
        HStack(spacing: Theme.Space.xs) {
          Text(isArchiving ? "Archiving…" : detail)
            .font(.rowDetail)
            .foregroundStyle(Color.inkSecondary)
            .lineLimit(1)
          if let agents = accessories.agents {
            AgentChip(kind: agents.kind, count: agents.count)
          }
        }
      }
      Spacer(minLength: Theme.Space.xs)
      if isArchiving {
        ProgressView().controlSize(.small)
      }
      if let changes = worktree.changes {
        ChangeStats(changes: changes)
      }
      if let pullRequest = worktree.pullRequest {
        PullRequestTag(pullRequest: pullRequest)
      }
    }
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
    // Old data stays readable but reads as old.
    .opacity(isStale || isArchiving ? 0.5 : 1)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("worktree-row")
  }

  /// The branch when it says something the name does not, and the tabs.
  private var detail: String {
    let tabs: String
    switch worktree.tabs.count {
    case 0: tabs = "No terminals"
    case 1: tabs = "1 tab"
    default: tabs = "\(worktree.tabs.count) tabs"
    }
    guard let branch = worktree.branch, branch != worktree.name else { return tabs }
    return "\(branch) · \(tabs)"
  }
}

/// The row's leading mark, the Mac's `WorktreeRowIcon`: a bell while the
/// worktree has unread notifications, else the Pull Request's state when
/// the branch has one, else a star for the main checkout and the branch
/// mark for the others, in amber for a pinned worktree. The Pull Request
/// and branch marks are the Mac's own assets.
private struct WorktreeGlyph: View {
  let worktree: IPC.WorktreeSummary
  let hasUnread: Bool

  var body: some View {
    image
      .foregroundStyle(tint)
      .accessibilityLabel(label)
  }

  @ViewBuilder
  private var image: some View {
    if hasUnread {
      symbol("bell.fill")
    } else if let pullRequest = worktree.pullRequest {
      asset(pullRequest.rowIconName)
    } else if worktree.isMain == true {
      symbol("star.fill")
    } else {
      asset("git-branch")
    }
  }

  private func symbol(_ name: String) -> some View {
    // The view carries the label.
    // swiftlint:disable:next accessibility_label_for_image
    Image(systemName: name)
      .font(.system(size: 14, weight: .medium))
  }

  private func asset(_ name: String) -> some View {
    // swiftlint:disable:next accessibility_label_for_image
    Image(name)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .frame(width: 17, height: 17)
  }

  private var tint: Color {
    if hasUnread { return .needsInput }
    if let pullRequest = worktree.pullRequest { return pullRequest.tint }
    return worktree.isPinned && worktree.isMain != true ? .needsInput : .inkSecondary
  }

  private var label: String {
    let unread = hasUnread ? "Unread notifications, " : ""
    if let pullRequest = worktree.pullRequest { return unread + pullRequest.spokenState }
    return unread + (worktree.isMain == true ? "Main checkout" : "Worktree")
  }
}

/// Uncommitted lines as the Mac's `+N −M`.
private struct ChangeStats: View {
  let changes: IPC.ChangeSummary

  var body: some View {
    HStack(spacing: 3) {
      if changes.additions > 0 {
        Text("+\(changes.additions)").foregroundStyle(Color.working)
      }
      if changes.deletions > 0 {
        Text("−\(changes.deletions)").foregroundStyle(Color.failure)
      }
    }
    .font(.system(size: 12, weight: .medium).monospacedDigit())
    .lineLimit(1)
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(changes.additions) additions, \(changes.deletions) deletions")
  }
}

private struct PullRequestTag: View {
  let pullRequest: IPC.PullRequestSummary

  var body: some View {
    Text("#\(pullRequest.number)")
      .font(.system(size: 12, weight: .medium).monospacedDigit())
      .foregroundStyle(pullRequest.tint)
      .padding(.horizontal, 7)
      .padding(.vertical, 2.5)
      .background(pullRequest.tint.opacity(0.14), in: .capsule)
      .fixedSize()
      .accessibilityLabel("\(pullRequest.spokenState) \(pullRequest.number)")
  }
}

private struct UnreadMark: View {
  var body: some View {
    Image(systemName: "bell.fill")
      .font(.system(size: 12))
      .foregroundStyle(Color.needsInput)
      .accessibilityLabel("Unread notifications")
  }
}

extension IPC.PullRequestSummary {
  /// GitHub's colours: green open, purple merged, red closed, grey draft.
  fileprivate var tint: Color {
    if isDraft, state == "open" { return .offline }
    switch state {
    case "merged": return .merged
    case "closed": return .failure
    default: return .working
    }
  }

  /// The Mac's asset for the Pull Request's state.
  fileprivate var rowIconName: String {
    if isDraft, state == "open" { return "git-pull-request-draft" }
    switch state {
    case "merged": return "git-merge"
    case "closed": return "git-pull-request-closed"
    default: return "git-pull-request"
    }
  }

  fileprivate var spokenState: String {
    if isDraft, state == "open" { return "Draft pull request" }
    switch state {
    case "merged": return "Merged pull request"
    case "closed": return "Closed pull request"
    default: return "Open pull request"
    }
  }
}
