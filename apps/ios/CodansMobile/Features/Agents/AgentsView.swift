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
                AgentRow(entry: entry, kind: group.kind, project: store.browser.project(id: entry.projectID))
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
  /// The agent's project on the Mac, for its color and its remote mark.
  let project: IPC.ProjectSummary?

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      AgentLogo(agent: entry.agent)
        .frame(width: 26)
      VStack(alignment: .leading, spacing: 3) {
        Text(AgentRowText.title(for: entry))
          .font(.system(size: 17))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
        HStack(spacing: Theme.Space.xs) {
          Text(entry.worktreeName)
            .foregroundStyle(Color.inkSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Text(entry.projectName)
            .foregroundStyle(project?.glyphTint ?? Color.inkTertiary)
            .lineLimit(1)
            .truncationMode(.middle)
          if project?.isRemote == true {
            Image(systemName: ProjectMark.remoteSymbol)
              .font(.system(size: 11))
              .foregroundStyle(Color.inkTertiary)
              .accessibilityLabel("Remote")
          }
        }
        .font(.rowDetail)
      }
      Spacer(minLength: Theme.Space.xs)
      if let since = AgentRowText.date(entry.since) {
        TimelineView(.everyMinute) { context in
          Text(AgentRowText.elapsed(from: since, to: context.date))
            .font(.rowDetail.monospacedDigit())
            .foregroundStyle(kind == .needsInput ? Color.needsInput : Color.inkTertiary)
            .accessibilityLabel("For \(AgentRowText.elapsed(from: since, to: context.date))")
        }
      }
      AgentStateIcon(state: entry.state)
    }
    .padding(.vertical, 10)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("agent-row")
  }
}

/// What an agent's row says, as on the Mac: the session's or the tab's own
/// title when it has one, else the agent's name. The worktree and the
/// project follow on the second line.
enum AgentRowText {
  static func title(for entry: IPC.AgentStateEntry) -> String {
    title(sessionTitle: entry.title, tabTitle: entry.tabTitle, agentName: entry.agentName)
  }

  static func title(sessionTitle: String?, tabTitle: String?, agentName: String) -> String {
    [sessionTitle, tabTitle]
      .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty } ?? agentName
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
