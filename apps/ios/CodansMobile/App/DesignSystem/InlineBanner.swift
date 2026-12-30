import SwiftUI

/// A non-blocking strip above content: a status dot, a title, a detail
/// line and at most one action. Used for reconnecting, offline and stale
/// states; the content under it stays usable. With `isFloating` it is a
/// panel over the content instead of a strip in the layout: rounder, and
/// lifted off whatever it covers by a shadow.
struct InlineBanner<Detail: View>: View {
  let color: Color
  var pulses = false
  let title: String
  @ViewBuilder let detail: () -> Detail
  var actionTitle: String?
  var action: (() -> Void)?
  var isFloating = false

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: isFloating ? Theme.Radius.panel : Theme.Radius.card, style: .continuous)
  }

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      StatusDot(color: color, pulses: pulses)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(Color.ink)
          .lineLimit(1)
        detail()
          .font(.system(size: 12))
          .foregroundStyle(Color.inkSecondary)
          .lineLimit(2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let actionTitle, let action {
        Button(actionTitle, action: action)
          .buttonStyle(.quietCompact)
          .fixedSize()
      }
    }
    .padding(.leading, Theme.Space.md)
    .padding(.trailing, Theme.Space.sm)
    .padding(.vertical, 10)
    .background(Color.surfaceElevated, in: shape)
    .overlay { shape.strokeBorder(Color.hairline) }
    .shadow(color: .black.opacity(isFloating ? 0.22 : 0), radius: 14, y: 6)
    .accessibilityElement(children: .combine)
  }
}
