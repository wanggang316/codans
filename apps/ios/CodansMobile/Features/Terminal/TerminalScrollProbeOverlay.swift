import SwiftUI

/// The last swipe's `TerminalScrollProbe` report over the terminal, while
/// Scroll diagnostics is on in Settings. A tap copies it.
struct TerminalScrollProbeOverlay: View {
  @AppStorage("terminal.scrollProbe.shown") private var isShown = false
  @State private var text: String?
  @State private var copied = false

  var body: some View {
    if isShown {
      Text(copied ? "Copied" : text ?? "Swipe over a full-screen program to measure it.")
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
        .accessibilityIdentifier("scroll-probe-report")
        .onTapGesture {
          guard let text else { return }
          UIPasteboard.general.string = text
          copied = true
          Task {
            try? await Task.sleep(for: .seconds(1))
            copied = false
          }
        }
        .onAppear { text = TerminalScrollProbe.shared.lastReport?.text }
        .onReceive(NotificationCenter.default.publisher(for: TerminalScrollProbe.didReport)) { _ in
          text = TerminalScrollProbe.shared.lastReport?.text
        }
    }
  }
}
