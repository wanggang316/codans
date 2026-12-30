import CodansCore
import ComposableArchitecture
import SwiftUI

/// Overlay UI for the Command Palette. Presented as a floating card
/// centered near the top of the window, over whatever the
/// `NavigationSplitView` is currently showing. Dismissal is driven by
/// the parent reducer's `@Presents` pattern — activating a row or
/// pressing Escape sends a state-clear back up so the `if let` wrapper
/// removes this view from the tree.
struct CommandPaletteView: View {
  @Bindable var store: StoreOf<CommandPaletteFeature>
  /// Sent by the parent when Esc / scrim / activation requests dismiss.
  /// We don't carry a `.dismissed` reducer action here because dismissal
  /// is just "parent nil-out the @Presents slot" — the feature itself
  /// has no teardown work to do.
  let onDismiss: () -> Void

  /// Corner radii tuned to read like a standard macOS popover (continuous
  /// corners). The row highlight sits one notch tighter than the outer card.
  private let cardCornerRadius: CGFloat = 12
  private let rowCornerRadius: CGFloat = 10

  @Environment(\.resolvedShortcuts) private var resolvedShortcuts
  @FocusState private var queryFocused: Bool

  var body: some View {
    ZStack(alignment: .top) {
      // Invisible click-catcher. No transition applied — the hit-area is already
      // transparent, so animating its opacity is wasted work that delays the
      // perceived appearance of the card.
      Color.clear
        .contentShape(.rect)
        .onTapGesture { onDismiss() }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Dismiss Command Palette")

      VStack(spacing: 0) {
        queryField
        // Hide divider + list until indexing finishes. The card collapses to
        // just the search field on first appear, which paints in one tick;
        // rows slot in below once `.indexed` resolves.
        if store.isIndexed {
          Divider()
          resultList
        }
      }
      .frame(maxWidth: 560)
      .floatingCard(cornerRadius: cardCornerRadius)
      .padding(.top, 80)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { queryFocused = true }
    // The `onAppear` request can be dropped: ⌘P pressed in a terminal leaves
    // that surface as first responder, and the overlay's field is not yet
    // focusable on the first tick. `queryFocused` then stays `true` with no
    // real focus, so the `onChange` guard below never fires and typing goes
    // to the pane. Check the window itself until the field editor holds it.
    .task { await claimQueryFieldFocus() }
    // The palette owns the keyboard while it is open. A terminal surface can
    // still claim first responder behind the overlay (focus restore after a
    // layout rebuild, `codans pane focus`); without this, the user's typing
    // and IME composition go to that pane instead of the query field.
    .onChange(of: queryFocused) { _, focused in
      guard !focused else { return }
      FocusTrace.record("command palette lost focus", responder: NSApp.keyWindow?.firstResponder)
      queryFocused = true
    }
  }

  /// Moves keyboard focus into the query field when the window's first
  /// responder is anything but a text editor. Retries over ~0.4s because the
  /// field joins the window a tick or two after the overlay is inserted.
  private func claimQueryFieldFocus() async {
    for delayMs in [0, 16, 50, 100, 200] {
      if delayMs > 0 {
        try? await Task.sleep(for: .milliseconds(delayMs))
      }
      guard !Task.isCancelled, let window = NSApp.keyWindow else { return }
      let responder = window.firstResponder
      // The field editor (an `NSTextView`) is the first responder while the
      // query field is focused.
      if responder is NSText { return }
      FocusTrace.record("command palette query field has no focus", responder: responder)
      // A terminal surface keeps first responder over a SwiftUI focus
      // request; drop it first so the field can take the focus.
      if responder is GhosttySurfaceView {
        window.makeFirstResponder(nil)
      }
      // Re-arm the binding: setting `true` while it already reads `true`
      // is a no-op for SwiftUI.
      queryFocused = false
      await Task.yield()
      queryFocused = true
    }
  }

  private var queryField: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField(
        "Quick action…",
        text: $store.query.sending(\.queryChanged)
      )
      .textFieldStyle(.plain)
      .font(.system(size: 15))
      .focused($queryFocused)
      .onKeyPress(.escape) {
        onDismiss()
        return .handled
      }
      .onKeyPress(.upArrow) {
        store.send(.selectionMoved(.up))
        return .handled
      }
      .onKeyPress(.downArrow) {
        store.send(.selectionMoved(.down))
        return .handled
      }
      // Commit on the physical Return key only — NOT via `.onSubmit`, which
      // also fires when the field resigns first responder. A row click blurs
      // the field, so an `.onSubmit` here would commit the *selected* row
      // (recency top) before the click's `.rowTapped` lands, silently
      // activating the wrong command.
      .onKeyPress(.return) {
        store.send(.selectionCommitted)
        return .handled
      }
    }
    .padding(.horizontal, 14)
    .frame(height: 48)
  }

  @ViewBuilder
  private var resultList: some View {
    if store.filtered.isEmpty {
      Text(store.query.isEmpty ? "No commands available." : "No matching commands.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(24)
        .frame(maxWidth: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 1) {
            ForEach(store.filtered) { item in
              row(item, selected: item.id == store.selectionID)
                .id(item.id)
                .contentShape(Rectangle())
                .onTapGesture { store.send(.rowTapped(item.id)) }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(accessibilityLabel(for: item))
                .accessibilityHint(item.subtitle ?? "")
            }
          }
          .padding(.horizontal, 6)
          .padding(.vertical, 6)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 360)
        .onChange(of: store.selectionID) { _, newID in
          guard let newID else { return }
          withAnimation(.easeOut(duration: 0.12)) {
            proxy.scrollTo(newID, anchor: .center)
          }
        }
      }
    }
  }

  private func row(_ item: CommandPaletteItem, selected: Bool) -> some View {
    HStack(spacing: 10) {
      if let worktreeRow = item.worktreeRow {
        worktreeLabel(worktreeRow)
      } else {
        // Like the Agents view, the selected row darkens its glyph so selection
        // does not rely on the background wash alone.
        StoredIconGlyph(icon: item.icon)
          .frame(width: 20)
          .foregroundStyle(selected ? .primary : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).font(.system(size: 13))
          if let subtitle = item.subtitle {
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      Spacer()
      if let chord = chordDisplay(for: item) {
        Text(chord)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background {
      if selected {
        // Translucent gray wash, like the Agents view row but deeper: the glass
        // card is lighter than the Agents panel, and keyboard navigation needs
        // the selected row to stand out. An opaque system selection color
        // would sit on the glass as a flat slab instead of taking on the tint
        // of the content beneath.
        RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
          .fill(Color.gray.opacity(0.16))
      }
    }
  }

  /// A worktree switch row: the same icon, headline, and context row as the
  /// worktree detail header. The icon keeps its tint on the selected row;
  /// the row background alone shows selection.
  private func worktreeLabel(_ worktreeRow: CommandPaletteItem.WorktreeRow) -> some View {
    WorktreeIdentityLabel(
      identity: worktreeRow.identity,
      worktreeID: worktreeRow.worktreeID,
      snapshot: worktreeRow.snapshot,
      gitPlatformKind: worktreeRow.gitPlatformKind,
      // Center the 14pt icon in the 20pt glyph column of the generic rows and
      // align the headline with their titles.
      iconSpacing: 13,
      rowSpacing: 2,
      contextAccessibilityID: "command_palette.worktree_context"
    ) {
      Text(worktreeRow.identity.headline)
        .font(.system(size: 13))
        .lineLimit(1)
    }
    .padding(.leading, 3)
  }

  /// The row label overrides the label of each child, the Remote Project
  /// marker included, so a remote row names its host in the row label. A
  /// worktree switch row names the action, which the row no longer shows.
  private func accessibilityLabel(for item: CommandPaletteItem) -> String {
    let label = item.worktreeRow == nil ? item.title : "Switch to Worktree: \(item.title)"
    guard let authority = item.remoteAuthority else { return label }
    return "\(label), Remote host \(authority)"
  }

  /// Prefer the registry-derived chord when the item declares a `commandID` and the resolved
  /// map has an enabled binding. Falls back to the literal `KeyEquivalentDescriptor` —
  /// retained so per-script and ad-hoc items can still surface a hint without a registry
  /// entry.
  private func chordDisplay(for item: CommandPaletteItem) -> String? {
    if let id = item.commandID,
      let resolved = resolvedShortcuts[id], resolved.isEnabled,
      let binding = resolved.binding
    {
      return ShortcutDisplay.chord(for: binding)
    }
    return item.shortcut.map { $0.keys.joined() }
  }
}
