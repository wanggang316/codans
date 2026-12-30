import CodansCore
import SwiftUI

/// An agent's brand mark, as the Mac's Agents View draws it. The marks are
/// the Mac's own assets, template-rendered so they take the tint. An agent
/// this build does not know gets a plain sparkle.
struct AgentLogo: View {
  /// `AgentKind.rawValue`, as the Mac sends it.
  let agent: String
  var size: CGFloat = 22
  var tint = Color.inkSecondary

  var body: some View {
    glyph
      .frame(width: size, height: size)
      .foregroundStyle(tint)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private var glyph: some View {
    if let kind = AgentKind(rawValue: agent) {
      Image(AgentCatalog.descriptor(for: kind).iconAssetName)
        .resizable()
        .scaledToFit()
        // The Codex mark has less padding of its own than the others.
        .padding(kind == .codex ? size * 0.15 : 0)
        .accessibilityHidden(true)
    } else {
      Image(systemName: "sparkles")
        .resizable()
        .scaledToFit()
        .padding(size * 0.1)
        .accessibilityHidden(true)
    }
  }
}

/// An agent's state as the Mac's Agents View marks it: a raised hand while
/// it waits for input, a grid that fills while it works, a check when it
/// is done, a triangle for an error, a dashed circle while idle.
struct AgentStateIcon: View {
  /// The wire state: `idle` / `working` / `blocked` / `done` / `error`.
  let state: String
  var size: CGFloat = 18

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    icon
      .frame(width: size, height: size)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Self.spoken(state))
  }

  @ViewBuilder
  private var icon: some View {
    switch state {
    case "blocked": symbol("hand.raised.fill", Color.needsInput)
    case "working":
      ActivityGrid(size: size * 0.9, isAnimating: !reduceMotion)
        .foregroundStyle(Color.ink)
    case "done": symbol("checkmark.circle.fill", Color.working)
    case "error": symbol("exclamationmark.triangle.fill", Color.failure)
    default: symbol("circle.dashed", Color.inkTertiary)
    }
  }

  private func symbol(_ name: String, _ color: Color) -> some View {
    Image(systemName: name)
      .font(.system(size: size * 0.85, weight: .medium))
      .foregroundStyle(color)
      .accessibilityHidden(true)
  }

  static func spoken(_ state: String) -> String {
    switch state {
    case "blocked": return "Needs input"
    case "working": return "Working"
    case "done": return "Done"
    case "error": return "Failed"
    default: return "Idle"
    }
  }
}

/// The Mac's working mark: nine squares, each fading out over a 3 s cycle,
/// staggered from the bottom leading corner to the top trailing one.
private struct ActivityGrid: View {
  let size: CGFloat
  let isAnimating: Bool

  /// When each square starts its fade, row 0 on top.
  private static let beginOffsets: [[Double]] = [
    [1.4, 1.6, 1.8],
    [0.8, 1.0, 1.2],
    [0.2, 0.4, 0.6],
  ]
  private static let cycle = 3.0

  var body: some View {
    let cell = size * (4.0 / 16.0)
    let gap = size * (2.0 / 16.0)
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
      let now = context.date.timeIntervalSinceReferenceDate
      VStack(spacing: gap) {
        ForEach(0..<3, id: \.self) { row in
          HStack(spacing: gap) {
            ForEach(0..<3, id: \.self) { column in
              Rectangle()
                .frame(width: cell, height: cell)
                .opacity(isAnimating ? opacity(now: now, row: row, column: column) : 1)
            }
          }
        }
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }

  /// Full to clear over the first 90 % of the cycle, then clear.
  private func opacity(now: Double, row: Int, column: Int) -> Double {
    let elapsed = now - Self.beginOffsets[row][column]
    let phase = elapsed >= 0 ? elapsed.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle : 0
    return phase < 0.9 ? 1 - phase / 0.9 : 0
  }
}
