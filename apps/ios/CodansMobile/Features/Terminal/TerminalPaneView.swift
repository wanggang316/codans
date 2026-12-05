import CodansIPC
import ComposableArchitecture
import SwiftUI
import UIKit

/// Keyboard state for the pane that takes the keyboard. Shared between the
/// pane (a tap on its screen raises the keyboard; its composition bubble)
/// and the input chrome, which on the iPad sits under the whole split
/// layout rather than inside one pane.
@MainActor
@Observable
final class TerminalKeyboardState {
  var isFocused = false
  var showsSoftwareKeyboard = false
  /// IME composition in progress, floated over the pane until committed.
  var markedText: String?
  var isComposing = false

  // Explicit: a synthesized isolated deinit on a SwiftUI-owned observable
  // has crashed on release.
  deinit {}

  func raiseKeyboard() {
    isFocused = true
    showsSoftwareKeyboard = true
  }
}

/// One pane's live terminal with everything around it: the connecting,
/// reconnecting, exited and failed states, the "not open on your Mac"
/// notice, rejection toasts, the jump-to-bottom button and the IME
/// composition bubble. With `showsInputChrome` it also carries the key
/// bar and compose card underneath; the iPad split layout instead shows
/// one shared `TerminalInputChrome` under all its panes.
struct TerminalPaneView: View {
  @Bindable var store: StoreOf<TerminalStreamFeature>
  let agent: String?
  /// The pane's agent as the Mac reports it, when it runs one.
  var agentStatus: TerminalAgentStatus?
  /// The keyboard state when this pane takes the keyboard; nil for the
  /// iPad's other split panes.
  var keyboard: TerminalKeyboardState?
  var showsInputChrome = true
  var onShortcut: (TerminalHardwareShortcut) -> Void = { _ in }
  var onCloseRequested: () -> Void = {}
  /// What the connection to the Mac is doing, shown instead of "Connecting
  /// to the terminal" while the session itself is not live yet.
  var connectionStatus: String?
  /// The Mac's name, for the in-use notice.
  var macName: String?
  /// The pane's agent conversation, when it is shown instead of the
  /// terminal (D82). The terminal stays underneath, streaming: it carries
  /// what the user sends and the agent's prompts.
  var chat: StoreOf<TranscriptFeature>?

  private var hasKeyboard: Bool { keyboard != nil && store.isInteractive }

  @State private var isApproximateHintShown = false
  /// `isInUseOnMac` after it has held for a moment: a fresh stream shows
  /// the Mac's grid for an instant before the daemon applies the claim.
  @State private var showsInUseOnMac = false
  /// `isShowingMacLayout` after the same moment, until it has been read.
  @State private var showsMacLayoutHint = false
  @Environment(\.scenePhase) private var scenePhase
  /// The Mac's terminal colours; reading them here redraws on a change.
  private var theme: TerminalTheme { TerminalThemeStore.shared.theme }

  var body: some View {
    VStack(spacing: 0) {
      screen
        .overlay {
          if let chat {
            TranscriptView(
              store: chat, agentName: agentStatus?.name, isAgentWorking: agentStatus?.kind == .working
            )
            .transition(.opacity)
          }
        }
        .overlay(alignment: .top) {
          topNotices.themeAnimation(isApproximateHintShown).themeAnimation(showsMacLayoutHint)
        }
        .overlay(alignment: .bottom) { bottomOverlays }
        .overlay(alignment: .topLeading) { TerminalScrollProbeOverlay() }
      if showsInputChrome, let keyboard {
        if store.isInteractive {
          TerminalInputChrome(
            store: store, agent: agent, agentStatus: agentStatus, keyboard: keyboard, onShortcut: onShortcut,
            showsKeys: chat == nil)
        } else {
          TerminalViewOnlyBar()
        }
      }
    }
    // Down into the home indicator area when nothing sits below the
    // screen, but never up under the navigation bar, which keeps the
    // app's appearance.
    .background(theme.background.color, ignoresSafeAreaEdges: .bottom)
    .task {
      store.screen.replaySeatSize()
      store.send(.task)
    }
    .task(id: store.fidelity == .approximate && store.phase == .live) { await hideApproximateHintLater() }
    .task(id: store.isInUseOnMac) { await settleInUseOnMac() }
    .task(id: store.isShowingMacLayout) { await showMacLayoutHint() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { store.send(.movedToBackground) }
    }
  }

  // MARK: - Screen

  @ViewBuilder
  private var screen: some View {
    ZStack {
      theme.background.color
      // Laid out before the first frame, hidden, so the device's grid is
      // known when the stream opens and the Mac can give it a seat.
      TerminalScreen(model: store.screen) {
        guard hasKeyboard else { return }
        keyboard?.raiseKeyboard()
      }
      .opacity(store.grid == nil ? 0 : store.isStale ? 0.35 : 1)
      .allowsHitTesting(store.grid != nil)
      .accessibilityHidden(store.grid == nil)
      .themeAnimation(store.isStale)
      .accessibilityIdentifier(store.grid == nil ? "terminal-screen-pending" : "terminal-screen")
      switch store.phase {
      case .connecting:
        if store.grid == nil {
          TerminalConnectingView(
            ink: theme.foreground.color,
            message: store.isConnected ? "Connecting to the terminal…" : connectionStatus ?? "Waiting for your Mac…")
        }
      case .reconnecting:
        // While the Mac itself is unreachable the banner above the
        // terminal says so; this is for a stream dropping on its own.
        StatusCapsule(symbol: "arrow.triangle.2.circlepath", text: "Reconnecting…", animates: true)
          .opacity(store.isConnected ? 1 : 0)
          .accessibilityIdentifier("terminal-reconnecting")
      case .failed(let message):
        TerminalFailedView(theme: theme, message: message) { store.send(.retryAttach) }
      case .live, .exited:
        if store.isStale {
          StatusCapsule(symbol: "arrow.triangle.2.circlepath", text: "Reconnecting…", animates: true)
            .opacity(store.isConnected ? 1 : 0)
            .accessibilityIdentifier("terminal-reconnecting")
        }
      }
      if showsInUseOnMac, !store.isStale {
        TerminalInUseOnMacOverlay(
          macName: macName, grid: store.grid, isTakingOver: store.isTakingOver,
          takeOver: { store.send(.fitToDeviceTapped) }
        )
        .transition(.opacity)
      }
    }
    .clipped()
    .themeAnimation(showsInUseOnMac)
  }

  /// The notice waits out the moment between a stream's first `reset` at
  /// the Mac's grid and the daemon applying this device's claim.
  private func settleInUseOnMac() async {
    guard store.isInUseOnMac else {
      showsInUseOnMac = false
      return
    }
    try? await Task.sleep(for: .milliseconds(600))
    guard !Task.isCancelled else { return }
    showsInUseOnMac = true
  }

  /// Says once why the pane is laid out for the Mac, then steps aside:
  /// the notice sits over the first rows of the screen.
  private func showMacLayoutHint() async {
    guard store.isShowingMacLayout else {
      showsMacLayoutHint = false
      return
    }
    // A pane nobody sees on the Mac shows the Mac's grid only for an
    // instant, until the daemon applies this device's claim.
    try? await Task.sleep(for: .milliseconds(600))
    guard !Task.isCancelled else { return }
    showsMacLayoutHint = true
    try? await Task.sleep(for: .seconds(8))
    guard !Task.isCancelled else { return }
    showsMacLayoutHint = false
  }

  @ViewBuilder
  private var topNotices: some View {
    if store.notice == .paneNotOpenOnMac {
      TerminalNotice(
        symbol: "macwindow",
        title: "Not open on your Mac",
        message: "Keys need the pane's terminal open in Codans on your Mac.",
        actionTitle: "Open on Mac",
        action: { store.send(.openOnMacTapped) }
      )
      .padding(.horizontal, Theme.Space.sm)
      .padding(.top, Theme.Space.xs)
      .transition(.opacity)
    } else if chat != nil {
      // The rest is about the terminal's grid, which the chat covers.
      EmptyView()
    } else if showsMacLayoutHint, store.isShowingMacLayout, !store.isStale {
      TerminalNotice(
        symbol: "macwindow",
        title: "Laid out for \(macName ?? "your Mac")",
        message: "Typing here fits it to this \(UIDevice.current.localizedModel).",
        actionTitle: store.isTakingOver ? "Fitting…" : "Fit",
        action: { store.send(.fitToDeviceTapped) }
      )
      .padding(.horizontal, Theme.Space.sm)
      .padding(.top, Theme.Space.xs)
      .transition(.opacity)
      .accessibilityIdentifier("terminal-mac-layout")
    } else if isApproximateHintShown, store.fidelity == .approximate, store.phase == .live {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
        Image(systemName: "info.circle")
          .accessibilityHidden(true)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white.opacity(0.65))
        Text("Started before this Codans version, so the first screen may be off. Restart the pane on your Mac to fix.")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.8))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .terminalBanner()
      .padding(.horizontal, Theme.Space.sm)
      .padding(.top, Theme.Space.xs)
      .transition(.opacity)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("terminal-approximate")
    }
  }

  /// The hint sits over the first rows of the screen, so it steps aside
  /// once read; the pane stays approximate until restarted on the Mac.
  private func hideApproximateHintLater() async {
    guard store.fidelity == .approximate, store.phase == .live else { return }
    isApproximateHintShown = true
    try? await Task.sleep(for: .seconds(6))
    isApproximateHintShown = false
  }

  @ViewBuilder
  private var bottomOverlays: some View {
    VStack(spacing: 8) {
      if let toast = store.toast {
        Text(toast)
          .font(.footnote)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.regularMaterial, in: .capsule)
          .environment(\.colorScheme, .dark)
          .transition(.opacity)
          .accessibilityIdentifier("terminal-toast")
      }
      if hasKeyboard, let markedText = keyboard?.markedText {
        // The composition floats here until the input method commits it;
        // none of it has reached the pane.
        Text(markedText)
          .font(.system(.body, design: .monospaced))
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(.thickMaterial, in: .rect(cornerRadius: 10))
          .overlay(alignment: .bottom) {
            Rectangle().fill(.primary).frame(height: 1.5).padding(.horizontal, 10).padding(.bottom, 4)
          }
          .accessibilityIdentifier("terminal-composition")
      }
      if case .exited(let reason) = store.phase {
        TerminalExitedBanner(reason: reason, canClose: store.isInteractive, onClose: onCloseRequested)
      }
      HStack {
        Spacer()
        if chat == nil, store.grid != nil, !store.screen.isFollowingBottom {
          Button {
            store.screen.jumpToBottom()
          } label: {
            Image(systemName: "arrow.down.to.line")
              .font(.system(size: 15, weight: .semibold))
              .frame(width: 40, height: 40)
              .background(.regularMaterial, in: .circle)
              .environment(\.colorScheme, .dark)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Jump to Bottom")
          .transition(.scale.combined(with: .opacity))
        }
      }
      .padding(.trailing, 12)
    }
    .padding(.bottom, 10)
    .themeAnimation(store.toast)
    .themeAnimation(store.screen.isFollowingBottom)
  }
}

// MARK: - Input chrome

/// The agent running in a pane: its name and what it is doing.
struct TerminalAgentStatus: Equatable {
  let name: String
  let kind: AgentGroup.Kind
}

/// What sits under the terminal that has the keyboard: the key bar or the
/// compose card, plus the invisible `TerminalInputView` that is first
/// responder. The key bar hides while a hardware keyboard is attached.
/// While the pane's agent waits on a numbered prompt, its options sit
/// above either as buttons (D73).
struct TerminalInputChrome: View {
  @Bindable var store: StoreOf<TerminalStreamFeature>
  let agent: String?
  var agentStatus: TerminalAgentStatus?
  let keyboard: TerminalKeyboardState
  var onShortcut: (TerminalHardwareShortcut) -> Void = { _ in }
  /// False under a chat: the message bar alone, without the terminal's
  /// keys. The compose card and the reply buttons stay.
  var showsKeys = true

  @State private var keyboardMonitor = HardwareKeyboardMonitor()

  private var showsKeyBar: Bool {
    !keyboard.isComposing && (!keyboardMonitor.isConnected || DemoMode.forcesKeyBar)
  }

  var body: some View {
    @Bindable var keyboard = keyboard
    VStack(spacing: 0) {
      if !store.screen.promptOptions.isEmpty {
        AgentReplyBar(options: store.screen.promptOptions, isEnabled: store.canSendInput) { option in
          store.send(.eventsRequested([.text(String(option.number))]))
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
      if keyboard.isComposing {
        TerminalComposeCard(
          draft: $store.composeDraft,
          isEnabled: store.canSendInput,
          agentName: agentStatus?.name,
          isAgentWorking: agentStatus?.kind == .working,
          onSend: { pressEnter in
            store.send(.composeSubmitted(pressEnter: pressEnter))
          },
          onStop: { store.send(.eventsRequested([.press("Escape")])) },
          onClose: {
            keyboard.isComposing = false
            keyboard.isFocused = true
          }
        )
        .transition(.move(edge: .bottom).combined(with: .opacity))
      } else if !showsKeys {
        if store.screen.promptOptions.isEmpty {
          AgentMessageBar(
            agentName: agentStatus?.name ?? "the agent",
            isAgentWorking: agentStatus?.kind == .working,
            isEnabled: store.canSendInput,
            compose: {
              keyboard.isFocused = false
              keyboard.isComposing = true
            },
            stop: { store.send(.eventsRequested([.press("Escape")])) }
          )
        }
      } else if showsKeyBar {
        // The reply buttons take the row while the agent waits on a choice.
        if let agentStatus, store.screen.promptOptions.isEmpty {
          AgentMessageBar(
            agentName: agentStatus.name,
            isAgentWorking: agentStatus.kind == .working,
            isEnabled: store.canSendInput,
            compose: {
              keyboard.isFocused = false
              keyboard.isComposing = true
            },
            stop: { store.send(.eventsRequested([.press("Escape")])) }
          )
        }
        keyBar
      }
    }
    .background {
      TerminalInputBridge(
        isFocused: $keyboard.isFocused,
        showsSoftwareKeyboard: keyboard.showsSoftwareKeyboard,
        handlers: inputHandlers
      )
      .frame(width: 1, height: 1)
      .accessibilityHidden(true)
    }
    .themeAnimation(keyboard.isComposing)
    .themeAnimation(store.screen.promptOptions)
    .themeAnimation(agentStatus)
    .onAppear {
      keyboard.isFocused = true
      store.screen.watchesPrompt = agentStatus?.kind == .needsInput
    }
    .onChange(of: agentStatus?.kind) { _, kind in store.screen.watchesPrompt = kind == .needsInput }
    .onDisappear {
      keyboard.isFocused = false
      keyboard.markedText = nil
      store.screen.watchesPrompt = false
    }
  }

  private var keyBar: some View {
    TerminalKeyBar(
      modifiers: store.modifiers,
      isKeyboardShown: keyboard.showsSoftwareKeyboard && keyboard.isFocused,
      agent: agent,
      isEnabled: store.canSendInput,
      actions: TerminalKeyBarActions(
        key: { store.send(.keyPressed(code: $0, mods: .none)) },
        text: { store.send(.textTyped($0)) },
        modifier: { store.send(.modifierTapped($0)) },
        events: { events in
          store.send(.eventsRequested(events))
          keyboard.isFocused = true
        },
        paste: {
          if let text = UIPasteboard.general.string, !text.isEmpty {
            store.send(.eventsRequested([.paste(text)]))
          }
        },
        compose: {
          keyboard.isFocused = false
          keyboard.isComposing = true
        },
        toggleKeyboard: {
          if keyboard.isFocused, keyboard.showsSoftwareKeyboard {
            keyboard.showsSoftwareKeyboard = false
          } else {
            keyboard.raiseKeyboard()
          }
        }
      )
    )
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
    .overlay {
      if let reason = store.inputDisabledReason {
        Text(reason)
          .font(.rowDetail)
          .foregroundStyle(Color.inkSecondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.bar)
      }
    }
  }

  private var inputHandlers: TerminalInputBridge.Handlers {
    TerminalInputBridge.Handlers(
      text: { store.send(.textTyped($0)) },
      key: { store.send(.keyPressed(code: $0, mods: $1)) },
      paste: { store.send(.eventsRequested([.paste($0)])) },
      markedText: { keyboard.markedText = $0 },
      shortcut: { shortcut in
        switch shortcut {
        case .zoomIn: store.screen.zoom(by: 1.25)
        case .zoomOut: store.screen.zoom(by: 0.8)
        case .clear: store.send(.eventsRequested([.ctrl("l")]))
        default: onShortcut(shortcut)
        }
      }
    )
  }
}

// MARK: - View only

/// Where the key bar would be for a device the Mac paired as view only:
/// without it a tap on the screen does nothing and nothing says why.
struct TerminalViewOnlyBar: View {
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
      Image(systemName: "eye")
        .accessibilityHidden(true)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.inkSecondary)
      VStack(alignment: .leading, spacing: 2) {
        Text("View only")
          .font(.caption13)
          .foregroundStyle(Color.ink)
        Text("To type here, set this device to “View and type” in Codans Settings › Remote Access on your Mac.")
          .font(.rowDetail)
          .foregroundStyle(Color.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Space.md)
    .padding(.vertical, Theme.Space.sm)
    .frame(maxWidth: .infinity)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("terminal-view-only")
  }
}

// MARK: - Input bridge

/// Puts a `TerminalInputView` in the hierarchy and keeps its first
/// responder state in step with `isFocused`.
struct TerminalInputBridge: UIViewRepresentable {
  struct Handlers {
    var text: (String) -> Void
    var key: (String, IPC.TerminalKeyModifiers) -> Void
    var paste: (String) -> Void
    var markedText: (String?) -> Void
    var shortcut: (TerminalHardwareShortcut) -> Void
  }

  @Binding var isFocused: Bool
  let showsSoftwareKeyboard: Bool
  let handlers: Handlers

  func makeUIView(context: Context) -> TerminalInputView {
    let view = TerminalInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    view.backgroundColor = .clear
    return view
  }

  func updateUIView(_ view: TerminalInputView, context: Context) {
    view.onText = handlers.text
    view.onKey = handlers.key
    view.onPaste = handlers.paste
    view.onMarkedTextChange = handlers.markedText
    view.onShortcut = handlers.shortcut
    view.showsSoftwareKeyboard = showsSoftwareKeyboard
    let wantsFocus = isFocused
    // Responder changes during a SwiftUI update are deferred to after it.
    DispatchQueue.main.async {
      if wantsFocus, !view.isFirstResponder, view.window != nil {
        view.becomeFirstResponder()
      } else if !wantsFocus, view.isFirstResponder {
        view.resignFirstResponder()
      }
    }
  }
}

// MARK: - States

/// Drawn straight on the terminal's background, so in its foreground.
private struct TerminalConnectingView: View {
  let ink: Color
  let message: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(0..<6, id: \.self) { row in
        RoundedRectangle(cornerRadius: 3)
          .fill(ink.opacity(0.08))
          .frame(width: [220, 160, 250, 120, 190, 90][row], height: 10)
      }
      Text(message)
        .font(.footnote)
        .foregroundStyle(ink.opacity(0.6))
        .padding(.top, 6)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(16)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("terminal-connecting")
  }
}

/// Drawn straight on the terminal's background, so in its foreground.
private struct TerminalFailedView: View {
  let theme: TerminalTheme
  let message: String
  let retry: () -> Void

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle")
        .accessibilityHidden(true)
        .font(.title2)
      Text("Can't show this terminal")
        .font(.headline)
      Text(message)
        .font(.footnote)
        .multilineTextAlignment(.center)
        .foregroundStyle(theme.foreground.color.opacity(0.7))
      Button("Try Again", action: retry)
        .buttonStyle(TerminalButtonStyle(fill: theme.foreground.color, label: theme.background.color))
    }
    .foregroundStyle(theme.foreground.color)
    .padding(24)
    .frame(maxWidth: 320)
  }
}

/// A small pill over the dimmed screen.
struct StatusCapsule: View {
  let symbol: String
  let text: String
  var animates = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Label {
      Text(text)
    } icon: {
      Image(systemName: symbol)
        .accessibilityHidden(true)
        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: animates && !reduceMotion)
    }
    .font(.subheadline.weight(.medium))
    .foregroundStyle(.white)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.black.opacity(0.65), in: .capsule)
    .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
  }
}

private struct TerminalExitedBanner: View {
  let reason: String
  let canClose: Bool
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      StatusDot(color: .offline)
      VStack(alignment: .leading, spacing: 1) {
        Text("Process exited")
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
        if !reason.isEmpty {
          Text(reason)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.65))
            .lineLimit(1)
        }
      }
      Spacer(minLength: Theme.Space.xs)
      if canClose {
        Button("Close Pane", role: .destructive, action: onClose)
          .buttonStyle(.terminalQuiet)
          // A narrow split pane squeezes the text, never the button.
          .fixedSize()
      }
    }
    .terminalBanner()
    .padding(.horizontal, Theme.Space.sm)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-exited")
  }
}

/// A notice with one action, over the top of the screen.
struct TerminalNotice: View {
  let symbol: String
  let title: String
  let message: String
  let actionTitle: String
  let action: () -> Void

  var body: some View {
    HStack(spacing: Theme.Space.sm) {
      Image(systemName: symbol)
        .accessibilityHidden(true)
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(Color.needsInput)
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.system(size: 14, weight: .semibold))
        Text(message)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.65))
      }
      Spacer(minLength: Theme.Space.xs)
      Button(actionTitle, action: action)
        .buttonStyle(.terminal)
        .fixedSize()
    }
    .terminalBanner()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-notice")
  }
}

extension View {
  /// The terminal's counterpart of `InlineBanner`'s card: the same shape
  /// and padding, dark whatever the app's appearance or the terminal's
  /// theme, so it stands off any screen it sits on.
  func terminalBanner() -> some View {
    foregroundStyle(.white)
      .padding(.leading, Theme.Space.md)
      .padding(.trailing, Theme.Space.sm)
      .padding(.vertical, 10)
      .background(
        Color(white: 0.1).opacity(0.92), in: .rect(cornerRadius: Theme.Radius.card, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(.white.opacity(0.12))
      }
      .environment(\.colorScheme, .dark)
  }
}
