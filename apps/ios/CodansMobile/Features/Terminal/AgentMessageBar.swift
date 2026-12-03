import SwiftUI

/// The way to the agent from its pane (D76): a message field over the
/// keys, as a chat app has under its conversation. It is a button, not a
/// field: a tap opens the compose card, so the keyboard does not cover the
/// agent's output until the user starts to write. While the agent works,
/// Stop sits beside it.
struct AgentMessageBar: View {
  let agentName: String
  let isAgentWorking: Bool
  let isEnabled: Bool
  let compose: () -> Void
  let stop: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Button(action: compose) {
        Text("Message \(agentName)")
          .font(.body)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14)
          .frame(height: 36)
          .background(.fill.tertiary, in: .capsule)
          .contentShape(.capsule)
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens the message editor")
      .accessibilityIdentifier("agent-message-field")

      if isAgentWorking {
        Button {
          KeyHaptics.tap()
          stop()
        } label: {
          Image(systemName: "stop.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(width: 36, height: 36)
            .background(Color.ink, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
        .accessibilityHint("Interrupts \(agentName)")
        .accessibilityIdentifier("agent-stop")
        .transition(.scale.combined(with: .opacity))
      }
    }
    .padding(.horizontal, 10)
    .frame(height: 46)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.45)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("agent-message-bar")
  }
}
