import CodansIPC
import ComposableArchitecture
import SwiftUI

/// Every agent on the Mac, grouped by needs input / working / idle, shown
/// as a sheet from the home toolbar. Picking one hands its pane back to the
/// workspace, which opens its terminal.
struct AgentsView: View {
  let store: StoreOf<AppFeature>
  let onSelect: (IPC.AgentStateEntry) -> Void

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      list
        .background(Color.surface)
        .navigationTitle("Agents")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
              .fontWeight(.semibold)
          }
        }
    }
  }

  @ViewBuilder
  private var list: some View {
    let agents = store.agents
    if !agents.hasSnapshot {
      List {
        ForEach(0..<4, id: \.self) { index in
          SkeletonRow(variant: [0.2, 0.7, 0.45, 0.9][index])
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .accessibilityLabel(store.connection.health.title)
    } else if agents.entries.isEmpty {
      StateView(
        symbol: "sparkles",
        title: "No agents running",
        message: "Agents started in Codans on your Mac, or from the composer here, show up here.")
    } else {
      List {
        ForEach(agents.groups) { group in
          Section {
            ForEach(group.entries, id: \.paneID) { entry in
              Button {
                onSelect(entry)
              } label: {
                AgentRow(entry: entry, kind: group.kind)
              }
              .buttonStyle(.plain)
              .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
              .listRowSeparator(.hidden)
              // A sheet's plain list tints rows grey in dark mode; rows sit
              // on the page like the home list's.
              .listRowBackground(Color.clear)
            }
          } header: {
            HStack(spacing: 6) {
              Text(group.kind.title)
              Text("\(group.entries.count)")
                .foregroundStyle(Color.inkTertiary)
                .monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.inkSecondary)
            .textCase(nil)
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .opacity(store.connection.isLive ? 1 : 0.5)
    }
  }
}

private struct AgentRow: View {
  let entry: IPC.AgentStateEntry
  let kind: AgentGroup.Kind

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      StatusDot(color: kind.color, pulses: kind == .working, size: 8)
        .frame(width: 14)
      let text = AgentRowText(entry)
      VStack(alignment: .leading, spacing: 3) {
        Text(text.title)
          .font(.system(size: 17))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
        Text(text.detail)
          .font(.rowDetail)
          .foregroundStyle(Color.inkSecondary)
          .lineLimit(1)
      }
      Spacer(minLength: Theme.Space.xs)
      if let since = AgentRowText.date(entry.since) {
        TimelineView(.everyMinute) { context in
          Text(AgentRowText.elapsed(from: since, to: context.date))
            .font(.rowDetail.monospacedDigit())
            .foregroundStyle(kind == .needsInput ? Color.needsInput : Color.inkTertiary)
            .accessibilityLabel("In this state for \(AgentRowText.elapsed(from: since, to: context.date))")
        }
      }
      Image(systemName: "chevron.right")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.inkTertiary)
        .accessibilityHidden(true)
    }
    .padding(.vertical, 10)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityValue(kind.title)
    .accessibilityIdentifier("agent-row")
  }
}

/// What an agent's row says. The title is the session's or the tab's own
/// title when it has one, else the worktree: the agent's name alone does
/// not tell two rows apart. The detail then names what the title left out.
struct AgentRowText: Equatable {
  let title: String
  let detail: String

  init(_ entry: IPC.AgentStateEntry) {
    self.init(
      sessionTitle: entry.title, tabTitle: entry.tabTitle, agentName: entry.agentName,
      projectName: entry.projectName, worktreeName: entry.worktreeName)
  }

  init(sessionTitle: String?, tabTitle: String?, agentName: String, projectName: String, worktreeName: String) {
    let own = [sessionTitle, tabTitle]
      .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty && $0.caseInsensitiveCompare(agentName) != .orderedSame }
    if let own {
      title = own
      detail = "\(agentName) · \(projectName) › \(worktreeName)"
    } else {
      title = worktreeName
      detail = "\(agentName) · \(projectName)"
    }
  }

  /// The Mac's `since` stamp, with or without fractional seconds.
  static func date(_ stamp: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
  }

  /// How long, in one short unit: "now", "5m", "2h", "3d".
  static func elapsed(from start: Date, to now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(start) / 60)
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 60 * 24 { return "\(minutes / 60)h" }
    return "\(minutes / (60 * 24))d"
  }
}
