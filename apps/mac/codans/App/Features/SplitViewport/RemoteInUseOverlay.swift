import CodansCore
import SwiftUI

/// Over a pane a paired device has at its size.
///
/// The PTY then has the device's grid, which the Mac's surface draws in
/// its top-left corner over stale cells. The overlay dims the pane, names
/// the device that is using it and offers to take the pane over, which
/// hands the lead and the size back to the Mac and focuses the pane.
/// Clicks stop at the overlay: a program with mouse reporting on would
/// otherwise read a stray click as input and take the pane back from the
/// device. Typing in the pane takes it over as well, through zmx.
struct RemoteInUseOverlay: View {
  let paneID: PaneID
  @Environment(RemotePaneSizing.self) private var sizing: RemotePaneSizing?
  @Environment(HierarchyManager.self) private var hierarchyManager: HierarchyManager?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let info = sizing?.panes[paneID]
    ZStack {
      if let info {
        Rectangle()
          .fill(.black.opacity(0.45))
          .accessibilityHidden(true)
        ViewThatFits(in: .vertical) {
          card(info, isCompact: false)
          card(info, isCompact: true)
        }
        .padding(16)
        .transition(.opacity)
      }
    }
    // The card reads against the terminal's theme, not the app's.
    .environment(\.colorScheme, TerminalBackdrop.current(fallback: colorScheme).colorScheme)
    .animation(.easeInOut(duration: 0.2), value: info)
  }

  private func card(_ info: RemotePaneSizing.Sizing, isCompact: Bool) -> some View {
    let name = info.deviceName ?? "a paired device"
    let symbol = name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone.radiowaves.left.and.right"
    return VStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.system(size: isCompact ? 22 : 30, weight: .light))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text("In use on \(name)")
        .font(.headline)
        .multilineTextAlignment(.center)
      if !isCompact {
        Text("Laid out for its \(info.cols)×\(info.rows) screen. Take over to lay it out for this Mac; typing here does the same.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .monospacedDigit()
          .fixedSize(horizontal: false, vertical: true)
      }
      Button("Take Over") {
        sizing?.takeBack(paneID)
        hierarchyManager?.focusSurfaceView(for: paneID)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.regular)
      .padding(.top, 2)
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 18)
    .frame(maxWidth: 340)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(.separator, lineWidth: 0.5)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("remote-in-use-notice")
  }
}
