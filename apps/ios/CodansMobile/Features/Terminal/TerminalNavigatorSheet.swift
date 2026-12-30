import CodansIPC
import ComposableArchitecture
import SwiftUI
import UIKit

// MARK: - Header

/// The terminal page's title: the worktree's name over one line that says
/// what the agent on screen is doing (D67), else where the worktree lives.
/// Tabs and panes are not named here; the pane strip under the bar and the
/// navigator sheet carry them.
struct WorktreeTitle: View {
  let location: PaneLocation
  let agents: AgentsFeature.State
  let action: () -> Void

  @Environment(\.horizontalSizeClass) private var sizeClass

  /// The principal toolbar item is offered unlimited width, so a long
  /// worktree name would run under the back button and the menu button.
  private var maxWidth: CGFloat { sizeClass == .regular ? 420 : 210 }

  var body: some View {
    let status = Self.status(for: location, agents: agents)
    Button(action: action) {
      VStack(spacing: 2) {
        Text(location.worktree.name)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
          .truncationMode(.middle)
        // The state with the place when both fit whole, else the state
        // alone: a place cut to "st…" says nothing.
        Group {
          if status == nil {
            subtitle(nil, showsContext: true)
          } else {
            ViewThatFits(in: .horizontal) {
              subtitle(status, showsContext: true)
              subtitle(status, showsContext: false)
            }
          }
        }
        .font(.system(size: 12, weight: .medium))
      }
      .frame(maxWidth: maxWidth)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint("Shows tabs and panes")
    .accessibilityIdentifier("worktree-title")
  }

  private func subtitle(_ status: Status?, showsContext: Bool) -> some View {
    HStack(spacing: 5) {
      if let status {
        StatusDot(color: status.kind.color, pulses: status.kind == .working, size: 6)
        Text(status.text)
          .foregroundStyle(status.kind == .idle ? Color.inkSecondary : status.kind.color)
          .lineLimit(1)
      }
      if showsContext {
        if status != nil {
          Text("·")
            .foregroundStyle(Color.inkTertiary)
            .accessibilityHidden(true)
        }
        Text(Self.context(for: location, hasStatus: status != nil))
          .foregroundStyle(Color.inkSecondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
  }

  struct Status: Equatable {
    let kind: AgentGroup.Kind
    let text: String
  }

  /// The agent in the pane on screen, by name and state. Without one, the
  /// worktree's most urgent agents when they need input or are working, so
  /// a prompt waiting in another tab is not missed from a shell.
  static func status(for location: PaneLocation, agents: AgentsFeature.State) -> Status? {
    if let entry = agents.entries[location.pane.id] {
      let kind = AgentGroup.Kind(state: entry.state)
      return Status(kind: kind, text: "\(entry.agentName) · \(kind.shortTitle)")
    }
    guard let summary = agents.summary(forWorktree: location.worktree.id), summary.kind != .idle else { return nil }
    let text = summary.count > 1 ? "\(summary.kind.shortTitle) · \(summary.count)" : summary.kind.shortTitle
    return Status(kind: summary.kind, text: text)
  }

  /// The project, and the branch when it says something the worktree's
  /// name does not. Beside an agent's state only the project fits.
  static func context(for location: PaneLocation, hasStatus: Bool) -> String {
    guard !hasStatus, let branch = location.worktree.branch, branch != location.worktree.name else {
      return location.project.name
    }
    return "\(location.project.name) · \(branch)"
  }
}

/// The header's trailing button: opens the navigator sheet.
struct TerminalNavigatorButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "rectangle.stack")
        .accessibilityHidden(true)
    }
    .accessibilityLabel("Tabs and Panes")
    .accessibilityIdentifier("tab-menu")
  }
}

// MARK: - Sheet

/// The worktree's tabs with their split panes under them, and the tab and
/// pane actions (D52). A tab's panes are listed in split order, which is
/// how splits reach a phone. Presented from the bottom by the header's
/// menu button.
///
/// Picking a pane here is local to the phone: it never moves the Mac's
/// focus.
struct TerminalNavigatorSheet: View {
  enum CloseKind { case pane, tab }
  /// Who the pane is laid out for, when this device has a seat.
  enum Sizing { case fitted, mac }

  let location: PaneLocation
  let agents: AgentsFeature.State
  let canManage: Bool
  let select: (String) -> Void
  let newTab: () -> Void
  /// Opens the composer on this worktree, to start an agent in a new tab.
  let newAgent: () -> Void
  let split: (SplitDirection) -> Void
  let rename: () -> Void
  let openOnMac: () -> Void
  let sizing: Sizing?
  let fitToDevice: () -> Void
  let giveSizeBack: () -> Void
  let close: (CloseKind) -> Void
  /// Closes the sheet and runs the action once it is gone: an alert or a
  /// confirmation asked for while the sheet is still up would not show.
  let dismissThen: (@escaping () -> Void) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.Space.lg) {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
          NavigatorSectionTitle(text: location.worktree.tabs.count == 1 ? "Tab" : "Tabs")
          ForEach(location.worktree.tabs, id: \.id) { tab in
            NavigatorTabCard(
              tab: tab,
              currentPaneID: location.pane.id,
              agents: agents,
              select: { paneID in
                select(paneID)
                dismissThen {}
              }
            )
          }
        }
        if canManage {
          actions
        }
      }
      .padding(.horizontal, Theme.Space.md)
      .padding(.top, Theme.Space.xs)
      .padding(.bottom, Theme.Space.lg)
    }
    .background(Color.surface)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 1) {
          Text(location.worktree.name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.ink)
            .lineLimit(1)
            .truncationMode(.middle)
          Text(WorktreeTitle.context(for: location, hasStatus: false))
            .font(.system(size: 12))
            .foregroundStyle(Color.inkSecondary)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Done") { dismissThen {} }
          .accessibilityIdentifier("navigator-done")
      }
    }
    .accessibilityIdentifier("terminal-navigator")
  }

  // MARK: Actions

  @ViewBuilder
  private var actions: some View {
    VStack(alignment: .leading, spacing: Theme.Space.xs) {
      NavigatorSectionTitle(text: "Actions")
      NavigatorCard {
        NavigatorActionRow(title: "New Agent…", symbol: "sparkles") { dismissThen(newAgent) }
          .accessibilityIdentifier("navigator-new-agent")
      }
      HStack(spacing: Theme.Space.xs) {
        NavigatorTile(title: "New Tab", symbol: "plus.square.on.square") { dismissThen(newTab) }
        NavigatorTile(title: "Split Right", symbol: "rectangle.split.2x1") { dismissThen { split(.right) } }
        NavigatorTile(title: "Split Down", symbol: "rectangle.split.1x2") { dismissThen { split(.down) } }
      }
      NavigatorCard {
        switch sizing {
        case .mac:
          NavigatorActionRow(
            title: "Take Over on This \(UIDevice.current.localizedModel)",
            symbol: "arrow.down.right.and.arrow.up.left"
          ) { dismissThen(fitToDevice) }
          NavigatorDivider()
        case .fitted:
          NavigatorActionRow(title: "Give Size Back to Mac", symbol: "macwindow") { dismissThen(giveSizeBack) }
          NavigatorDivider()
        case nil:
          EmptyView()
        }
        NavigatorActionRow(title: "Rename Tab…", symbol: "pencil") { dismissThen(rename) }
        NavigatorDivider()
        NavigatorActionRow(title: "Open on Mac", symbol: "macwindow") { dismissThen(openOnMac) }
      }
      NavigatorCard {
        NavigatorActionRow(title: "Close Pane…", symbol: "xmark.square", isDestructive: true) {
          dismissThen { close(.pane) }
        }
        NavigatorDivider()
        NavigatorActionRow(title: "Close Tab…", symbol: "xmark.rectangle", isDestructive: true) {
          dismissThen { close(.tab) }
        }
      }
    }
  }
}

// MARK: - Tabs and panes

/// One tab as a card: the tab's row, and under it one indented row per
/// split pane when the tab is split.
private struct NavigatorTabCard: View {
  let tab: IPC.TabSummary
  let currentPaneID: String
  let agents: AgentsFeature.State
  let select: (String) -> Void

  private var isCurrent: Bool { tab.panes.contains { $0.id == currentPaneID } }
  private var isSplit: Bool { tab.panes.count > 1 }

  var body: some View {
    let ordered = TerminalLayout.orderedPaneIDs(in: tab)
    NavigatorCard(isHighlighted: isCurrent) {
      Button {
        // The tab on screen stays on its pane; another opens where the
        // Mac left it.
        if let paneID = isCurrent ? currentPaneID : TerminalLayout.landingPane(in: tab) { select(paneID) }
      } label: {
        tabRow
      }
      .buttonStyle(NavigatorRowStyle())
      .accessibilityIdentifier("navigator-tab")
      if isSplit {
        ForEach(Array(ordered.enumerated()), id: \.element) { index, paneID in
          if let pane = tab.panes.first(where: { $0.id == paneID }) {
            NavigatorDivider(leading: NavigatorMetrics.paneIndent)
            Button {
              select(paneID)
            } label: {
              paneRow(pane, number: index + 1)
            }
            .buttonStyle(NavigatorRowStyle())
            .accessibilityIdentifier("navigator-pane")
          }
        }
      }
    }
  }

  private var tabRow: some View {
    HStack(spacing: Theme.Space.sm) {
      Image(systemName: isSplit ? "rectangle.split.2x1" : "terminal")
        .accessibilityHidden(true)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(isCurrent ? Color.ink : Color.inkSecondary)
        .frame(width: NavigatorMetrics.symbolWidth)
      VStack(alignment: .leading, spacing: 2) {
        Text(tab.title ?? tab.handle ?? "Tab")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
          // The middle: a shell title keeps its user@host and the end of
          // its path.
          .truncationMode(.middle)
        if let detail = tabDetail {
          Text(detail)
            .font(.system(size: 12, design: isSplit ? .default : .monospaced))
            .foregroundStyle(Color.inkSecondary)
            .lineLimit(1)
            .truncationMode(.head)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // A split tab's panes carry their own chips and the checkmark.
      if !isSplit {
        if let kind = tab.panes.first.flatMap({ agents.kind(ofPane: $0.id) }) {
          AgentChip(kind: kind)
        }
        if isCurrent { NavigatorCheckmark() }
      }
    }
    .padding(.horizontal, Theme.Space.sm)
    .padding(.vertical, 10)
    .frame(minHeight: 48)
  }

  /// A split tab says how many panes it holds; a single pane, where it is.
  private var tabDetail: String? {
    guard isSplit else { return TerminalLayout.displayPath(tab.panes.first?.cwd) }
    return "\(tab.panes.count) panes"
  }

  private func paneRow(_ pane: IPC.PaneSummary, number: Int) -> some View {
    HStack(spacing: Theme.Space.sm) {
      Text("\(number)")
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .foregroundStyle(pane.id == currentPaneID ? Color.ink : Color.inkSecondary)
        .frame(width: 20, height: 20)
        .background(Color.surfaceMuted, in: .rect(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(TerminalDetailView.title(pane))
          .font(.system(size: 15, weight: pane.id == currentPaneID ? .semibold : .regular))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
          .truncationMode(.middle)
        if let cwd = TerminalLayout.displayPath(pane.cwd) {
          Text(cwd)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Color.inkSecondary)
            .lineLimit(1)
            .truncationMode(.head)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let kind = agents.kind(ofPane: pane.id) {
        AgentChip(kind: kind)
      }
      if pane.id == currentPaneID { NavigatorCheckmark() }
    }
    .padding(.leading, NavigatorMetrics.paneIndent)
    .padding(.trailing, Theme.Space.sm)
    .padding(.vertical, 8)
    .frame(minHeight: 44)
  }
}

// MARK: - Parts

private enum NavigatorMetrics {
  static let symbolWidth: CGFloat = 24
  /// Pane rows start under the tab's title.
  static let paneIndent: CGFloat = Theme.Space.sm + symbolWidth + Theme.Space.sm
}

private struct NavigatorSectionTitle: View {
  let text: String

  var body: some View {
    Text(text)
      .font(.caption13)
      .foregroundStyle(Color.inkSecondary)
      .padding(.leading, Theme.Space.xxs)
      .accessibilityAddTraits(.isHeader)
  }
}

/// A rounded group of rows; the tab on screen gets an ink outline.
private struct NavigatorCard<Content: View>: View {
  var isHighlighted = false
  @ViewBuilder let content: () -> Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
    VStack(spacing: 0, content: content)
      .background(Color.surfaceElevated)
      .clipShape(shape)
      .overlay {
        shape.strokeBorder(isHighlighted ? Color.ink.opacity(0.55) : Color.hairline, lineWidth: isHighlighted ? 1.5 : 1)
      }
  }
}

private struct NavigatorDivider: View {
  var leading: CGFloat = NavigatorMetrics.paneIndent

  var body: some View {
    Rectangle()
      .fill(Color.hairline)
      .frame(height: 1)
      .padding(.leading, leading)
  }
}

private struct NavigatorCheckmark: View {
  var body: some View {
    Image(systemName: "checkmark")
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(Color.ink)
      .accessibilityLabel("On screen")
  }
}

/// A row that fills its card's width and dims while pressed.
private struct NavigatorRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(.rect)
      .background(configuration.isPressed ? Color.surfaceMuted : Color.clear)
  }
}

private struct NavigatorActionRow: View {
  let title: String
  let symbol: String
  var isDestructive = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Space.sm) {
        Image(systemName: symbol)
          .accessibilityHidden(true)
          .font(.system(size: 15, weight: .medium))
          .frame(width: NavigatorMetrics.symbolWidth)
        Text(title)
          .font(.system(size: 16))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(isDestructive ? Color.failure : Color.ink)
      .padding(.horizontal, Theme.Space.sm)
      .frame(minHeight: 46)
    }
    .buttonStyle(NavigatorRowStyle())
  }
}

/// One of the three most used actions, side by side above the rest.
private struct NavigatorTile: View {
  let title: String
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: 6) {
        Image(systemName: symbol)
          .accessibilityHidden(true)
          .font(.system(size: 18, weight: .medium))
        Text(title)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .foregroundStyle(Color.ink)
      .frame(maxWidth: .infinity, minHeight: 64)
      .background(Color.surfaceElevated, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Color.hairline)
      }
      .contentShape(.rect)
    }
    .buttonStyle(NavigatorTileStyle())
  }
}

private struct NavigatorTileStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
  }
}
