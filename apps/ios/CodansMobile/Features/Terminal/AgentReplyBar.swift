import SwiftUI

/// The choices the agent in the pane is waiting on, as one row of buttons
/// above the keys: a tap answers the prompt with the option's digit. On a
/// phone the digits sit behind a keyboard that covers the question.
struct AgentReplyBar: View {
  let options: [AgentPromptOptions.Option]
  let isEnabled: Bool
  let choose: (AgentPromptOptions.Option) -> Void

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(options) { option in
          Button {
            KeyHaptics.tap()
            choose(option)
          } label: {
            HStack(spacing: 6) {
              Text("\(option.number)")
                .font(.system(size: 12, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 20, height: 20)
                .background(Color.needsInput, in: .circle)
              Text(option.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.leading, 7)
            .padding(.trailing, 12)
            .frame(height: 34)
            .background(Color(uiColor: .tertiarySystemFill), in: .capsule)
            .contentShape(.capsule)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Answer \(option.number), \(option.title)")
          .accessibilityIdentifier("agent-reply-\(option.number)")
        }
      }
      .padding(.horizontal, 8)
    }
    .frame(height: 46)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.45)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("agent-reply-bar")
  }
}
