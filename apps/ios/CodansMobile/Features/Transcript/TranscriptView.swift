import CodansCore
import ComposableArchitecture
import SwiftUI
import UIKit

/// An agent pane as a chat: what the user sent, what the agent answered,
/// and the tools it ran, each a card that opens to its output or diff.
/// The list scrolls on the phone alone; nothing here reaches the Mac.
struct TranscriptView: View {
  let store: StoreOf<TranscriptFeature>
  /// The agent's name as the Mac reports it.
  var agentName: String?
  var isAgentWorking = false

  @State private var position = ScrollPosition(edge: .bottom)
  @State private var isNearBottom = true
  /// Tool rows the user opened.
  @State private var expanded: Set<String> = []
  /// The row that was first before an earlier page arrived, to stay on.
  @State private var anchorBeforeOlder: String?

  private var name: String { agentName ?? "the agent" }

  var body: some View {
    ZStack {
      Color.surface
      switch store.phase {
      case .connecting:
        ProgressView()
          .accessibilityLabel("Loading the conversation")
      case .waiting:
        StateView(
          symbol: "bubble.left.and.text.bubble.right", title: "No messages yet",
          message: "Send \(name) a message to start.")
      case .ready where store.items.isEmpty:
        StateView(
          symbol: "bubble.left.and.text.bubble.right", title: "No messages yet",
          message: "Send \(name) a message to start.")
      case .ready, .unavailable, .failed:
        list
      }
    }
    .task { store.send(.task) }
    .accessibilityIdentifier("transcript")
  }

  private var list: some View {
    let rows = TranscriptRow.rows(from: store.items)
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if store.olderCursor != nil {
          olderButton(firstRowID: rows.first?.id)
        }
        ForEach(rows) { row in
          rowView(row)
            .id(row.id)
        }
        if isAgentWorking {
          WorkingRow(name: name)
        }
      }
      .scrollTargetLayout()
      .padding(.vertical, Theme.Space.sm)
    }
    // A margin, not padding on the rows: the list keeps its place by a
    // row's frame, and a row inset by padding pulls the list sideways
    // by the inset when the layout changes.
    .contentMargins(.horizontal, Theme.Space.md, for: .scrollContent)
    .defaultScrollAnchor(.bottom)
    .scrollPosition($position)
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 120
    } action: { _, nearBottom in
      isNearBottom = nearBottom
    }
    .onChange(of: rows.last?.id) { _, _ in
      // New rows pull the list down only while the user reads the end.
      if isNearBottom { position.scrollTo(edge: .bottom) }
    }
    .onChange(of: rows.first?.id) { _, _ in
      // An earlier page went in above: stay on the row that was first.
      if let anchor = anchorBeforeOlder {
        position.scrollTo(id: anchor, anchor: .top)
        anchorBeforeOlder = nil
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if !isNearBottom {
        Button {
          position.scrollTo(edge: .bottom)
        } label: {
          Image(systemName: "arrow.down")
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 40, height: 40)
            .background(.regularMaterial, in: .circle)
        }
        .buttonStyle(.plain)
        .padding(12)
        .accessibilityLabel("Jump to Latest")
        .transition(.scale.combined(with: .opacity))
      }
    }
    .themeAnimation(isNearBottom)
  }

  private func olderButton(firstRowID: String?) -> some View {
    Button {
      anchorBeforeOlder = firstRowID
      store.send(.loadOlderTapped)
    } label: {
      HStack(spacing: 6) {
        if store.isLoadingOlder { ProgressView().controlSize(.small) }
        Text(store.isLoadingOlder ? "Loading…" : "Load Earlier Messages")
          .font(.caption13)
      }
      .foregroundStyle(Color.inkSecondary)
      .frame(maxWidth: .infinity)
      .frame(height: 36)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(store.isLoadingOlder)
    .accessibilityIdentifier("transcript-load-earlier")
  }

  @ViewBuilder
  private func rowView(_ row: TranscriptRow) -> some View {
    switch row.content {
    case .user(let item):
      UserBubble(text: item.text ?? "", isTruncated: item.isTruncated == true)
    case .assistant(let item):
      VStack(alignment: .leading, spacing: 6) {
        TranscriptMarkdownView(text: item.text ?? "")
          .textSelection(.enabled)
        if item.isTruncated == true { TruncatedNote() }
      }
      .contextMenu {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.text }
      }
    case .tool(let call, let result):
      ToolCard(
        call: call, result: result,
        isRunning: result == nil && isAgentWorking,
        isExpanded: expanded.contains(row.id),
        toggle: {
          if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) }
        })
    case .notice(let text):
      Text(text)
        .font(.caption13)
        .foregroundStyle(Color.inkSecondary)
        .frame(maxWidth: .infinity)
    }
  }
}

// MARK: - Rows

/// What the user sent, on the trailing side as in any chat.
private struct UserBubble: View {
  let text: String
  let isTruncated: Bool

  var body: some View {
    HStack {
      Spacer(minLength: 40)
      VStack(alignment: .leading, spacing: 6) {
        Text(text)
          .font(.body)
          .foregroundStyle(Color.ink)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if isTruncated { TruncatedNote() }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(Color.surfaceElevated, in: .rect(cornerRadius: 18))
      .contextMenu {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("You: \(text)")
  }
}

/// One tool call with its result: a line that names it, open to the
/// output and, for an edit, the diff.
private struct ToolCard: View {
  let call: AgentTranscriptItem?
  let result: AgentTranscriptItem?
  let isRunning: Bool
  let isExpanded: Bool
  let toggle: () -> Void

  private var isError: Bool { result?.isError == true }
  private var hasDetail: Bool { result?.text != nil || result?.diff != nil || call?.toolSummary != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: toggle) {
        HStack(spacing: 8) {
          Image(systemName: isError ? "xmark.circle.fill" : Self.symbol(for: call?.toolName))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isError ? Color.failure : Color.inkSecondary)
            .frame(width: 18)
            .accessibilityHidden(true)
          Text(call?.toolName ?? "Tool result")
            .font(.caption13)
            .foregroundStyle(Color.ink)
            .layoutPriority(1)
          if let summary = call?.toolSummary {
            Text(summary)
              .font(.system(size: 12, design: .monospaced))
              .foregroundStyle(Color.inkSecondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 0)
          if isRunning {
            ProgressView().controlSize(.mini)
          } else if hasDetail {
            Image(systemName: "chevron.right")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(Color.inkTertiary)
              .rotationEffect(.degrees(isExpanded ? 90 : 0))
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(!hasDetail)
      .accessibilityHint(isExpanded ? "Hides the output" : "Shows the output")

      if isExpanded {
        detail
          .padding(.horizontal, 10)
          .padding(.bottom, 10)
      }
    }
    .background(Color.surface, in: .rect(cornerRadius: Theme.Radius.card))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Color.hairline))
    .themeAnimation(isExpanded)
  }

  @ViewBuilder
  private var detail: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let summary = call?.toolSummary {
        Text(summary)
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(Color.inkSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 2)
      }
      if let diff = result?.diff {
        DiffBlock(diff: diff)
      }
      if let text = result?.text {
        TranscriptCodeBlock(text: text, ink: isError ? .failure : .ink)
      }
      if result?.isTruncated == true { TruncatedNote() }
    }
  }

  static func symbol(for tool: String?) -> String {
    switch tool {
    case "Bash", "BashOutput", "KillShell": return "terminal"
    case "Edit", "MultiEdit", "Write", "NotebookEdit": return "pencil"
    case "Read": return "doc.text"
    case "Grep", "Glob", "ToolSearch": return "magnifyingglass"
    case "WebFetch", "WebSearch": return "globe"
    case "Task", "Agent": return "person.2"
    case "TodoWrite", "TaskCreate", "TaskUpdate": return "checklist"
    default: return "wrench.and.screwdriver"
    }
  }
}

/// An edit's diff: added lines green, removed lines red, scrolled
/// sideways as one block so the lines stay aligned.
private struct DiffBlock: View {
  let diff: String

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(TranscriptDiff.lines(diff)) { line in
          Text(line.text.isEmpty ? " " : line.text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(ink(line.kind))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(line.kind))
        }
      }
      .padding(.vertical, 8)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.surfaceElevated, in: .rect(cornerRadius: 10))
    .clipShape(.rect(cornerRadius: 10))
    .accessibilityLabel("Diff")
  }

  private func ink(_ kind: TranscriptDiff.LineKind) -> Color {
    switch kind {
    case .hunk: return .inkSecondary
    case .added: return .working
    case .removed: return .failure
    case .context: return .ink
    }
  }

  private func background(_ kind: TranscriptDiff.LineKind) -> Color {
    switch kind {
    case .added: return Color.working.opacity(0.12)
    case .removed: return Color.failure.opacity(0.12)
    case .hunk, .context: return .clear
    }
  }
}

/// Says a row was cut to its size limit, and where the rest is.
private struct TruncatedNote: View {
  var body: some View {
    Text("Cut for length. The terminal has all of it.")
      .font(.rowDetail)
      .foregroundStyle(Color.inkSecondary)
  }
}

/// The agent is working and its answer is not recorded yet: an answer
/// reaches the record whole, when it is finished.
private struct WorkingRow: View {
  let name: String

  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text("\(name) is working…")
        .font(.caption13)
        .foregroundStyle(Color.inkSecondary)
    }
    .frame(height: 28)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("transcript-working")
  }
}
