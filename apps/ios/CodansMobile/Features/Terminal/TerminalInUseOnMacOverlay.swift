import SwiftUI
import UIKit

/// Over a pane the Mac has at its size: the Mac's grid stays visible,
/// dimmed, under a card that names the Mac and takes the pane over.
///
/// Taps stop at the dim layer, so reading what the Mac shows cannot raise
/// the keyboard and take the pane by accident; the key bar still types,
/// and typing takes the pane over as well. In a small split tile the card
/// keeps only its title and button.
struct TerminalInUseOnMacOverlay: View {
  let macName: String?
  let grid: TerminalStreamFeature.Grid?
  let isTakingOver: Bool
  let takeOver: () -> Void

  private var name: String { macName ?? "your Mac" }

  var body: some View {
    ZStack {
      Color.black.opacity(0.55)
        .accessibilityHidden(true)
      ViewThatFits(in: .vertical) {
        card(isCompact: false)
        card(isCompact: true)
      }
      .padding(Theme.Space.md)
    }
    .environment(\.colorScheme, .dark)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-in-use-on-mac")
  }

  private func card(isCompact: Bool) -> some View {
    VStack(spacing: Theme.Space.sm) {
      Image(systemName: "desktopcomputer")
        .accessibilityHidden(true)
        .font(.system(size: isCompact ? 22 : 30, weight: .light))
        .foregroundStyle(.white.opacity(0.85))
      Text("In use on \(name)")
        .font(.system(size: 16, weight: .semibold))
        .multilineTextAlignment(.center)
      if !isCompact, let grid {
        Text("Laid out for its \(grid.cols)×\(grid.rows) screen. Take over to fit it to this \(UIDevice.current.localizedModel).")
          .font(.system(size: 13))
          .foregroundStyle(.white.opacity(0.65))
          .multilineTextAlignment(.center)
          .monospacedDigit()
          .fixedSize(horizontal: false, vertical: true)
      }
      Button(action: takeOver) {
        HStack(spacing: Theme.Space.xs) {
          if isTakingOver {
            ProgressView().controlSize(.small).tint(.black)
          }
          Text(isTakingOver ? "Taking Over…" : "Take Over")
        }
      }
      .buttonStyle(.terminal)
      .disabled(isTakingOver)
      .padding(.top, Theme.Space.xxs)
      .accessibilityIdentifier("terminal-take-over")
      if !isCompact {
        Text("Typing here takes it over too.")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.5))
      }
    }
    .foregroundStyle(.white)
    .padding(.horizontal, Theme.Space.lg)
    .padding(.vertical, Theme.Space.md)
    .frame(maxWidth: 320)
    .background(Color(white: 0.1).opacity(0.92), in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.12))
    }
  }
}

#Preview("In use on the Mac") {
  ZStack {
    Color.black
    TerminalInUseOnMacOverlay(
      macName: "Studio", grid: .init(cols: 170, rows: 48), isTakingOver: false, takeOver: {})
  }
}
