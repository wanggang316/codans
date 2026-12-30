import CodansCore
import SwiftUI

/// Draws a `WorktreeIdentity`: the leading icon and a two-row stack, the
/// headline over the context row ("worktree · project"). The worktree detail
/// header and the Command Palette switch rows share it, so a user recognises
/// the same record in the sidebar, the header, and the palette.
///
/// The caller supplies the headline view: the header wraps the text in its
/// branch popover button, the palette draws plain text.
struct WorktreeIdentityLabel<Headline: View>: View {
  let identity: WorktreeIdentity
  /// Unread state is read live from the notification rollup by this id.
  let worktreeID: WorktreeID
  let snapshot: PullRequestSnapshot?
  let gitPlatformKind: GitPlatformKind?
  let iconSpacing: CGFloat
  let rowSpacing: CGFloat
  /// Accessibility identifier of the context row.
  let contextAccessibilityID: String
  let headline: () -> Headline

  @Environment(RollupIndexProvider.self) private var notificationRollup: RollupIndexProvider?

  init(
    identity: WorktreeIdentity,
    worktreeID: WorktreeID,
    snapshot: PullRequestSnapshot?,
    gitPlatformKind: GitPlatformKind?,
    iconSpacing: CGFloat = 8,
    rowSpacing: CGFloat = 0,
    contextAccessibilityID: String = "worktree_header.context_text",
    @ViewBuilder headline: @escaping () -> Headline
  ) {
    self.identity = identity
    self.worktreeID = worktreeID
    self.snapshot = snapshot
    self.gitPlatformKind = gitPlatformKind
    self.iconSpacing = iconSpacing
    self.rowSpacing = rowSpacing
    self.contextAccessibilityID = contextAccessibilityID
    self.headline = headline
  }

  var body: some View {
    let hasUnread = notificationRollup?.current.unreadWorktrees.contains(worktreeID) == true
    HStack(spacing: iconSpacing) {
      leadingIcon(hasUnread: hasUnread)
      VStack(alignment: .leading, spacing: rowSpacing) {
        headline()
        contextRow
      }
    }
  }

  @ViewBuilder
  private func leadingIcon(hasUnread: Bool) -> some View {
    switch identity.icon {
    case .project(let icon, let color, let defaultSymbol):
      // The row stands for the Project itself, so it wears the Project's
      // icon — the same one the sidebar row draws, including a user-picked
      // one and the workspace default. `WorktreeRowIcon` knows only the
      // fixed folder glyph and would contradict the sidebar. Unread still
      // takes the slot, as it does on every row.
      if hasUnread {
        Image(systemName: "bell.fill")
          .resizable()
          .scaledToFit()
          .frame(width: 12, height: 12)
          .foregroundStyle(Color.orange)
          .frame(width: 14, height: 14)
          .accessibilityLabel("Has unread notifications")
      } else {
        ProjectIconView(icon: icon, color: color, size: 13, defaultSymbol: defaultSymbol)
          // Decorative, like the sidebar row's copy of it: the context row
          // already says "Workspace" or "Folder" in words. Sized to the slot
          // `WorktreeRowIcon` uses so the headline sits at the same offset.
          .frame(width: 14, height: 14)
      }
    case .worktree(let glyph, let isDefaultBranch):
      WorktreeRowIcon(
        snapshot: snapshot,
        rollup: snapshot.map { PullRequestBadge.CheckRollup.from(checks: $0.checkRollup) } ?? .noChecks,
        // Neither the header nor the palette draws the sidebar's selection
        // chrome, so the icon keeps its role tint.
        isSelected: false,
        glyph: glyph,
        hasUnreadNotification: hasUnread,
        isDefaultBranch: isDefaultBranch,
        gitPlatformKind: gitPlatformKind
      )
    }
  }

  /// Project name tint. Uses the project's configured color when set;
  /// otherwise keeps the caption `.secondary` hue.
  private var projectNameColor: Color {
    identity.projectColor?.swiftUIColor ?? .secondary
  }

  // The pin marker is not here: the pinned state attaches to the worktree's
  // overall identity, which the headline owns.
  private var contextRow: some View {
    HStack(spacing: 4) {
      switch identity.context {
      case .folderKind(let kind):
        // A path would be wider than the toolbar item can give it.
        Text(kind)
      case .group:
        Text("Group")
        Text("· \(identity.projectName)")
          .foregroundStyle(projectNameColor)
      case .worktree(let name):
        Text(name)
        Text("· \(identity.projectName)")
          .foregroundStyle(projectNameColor)
      case .projectOnly:
        Text(identity.projectName)
          .foregroundStyle(projectNameColor)
      }
      // Remote Project marker — same glyph + tooltip as the sidebar
      // project row, so the row names the host the worktree lives on.
      if let authority = identity.remoteAuthority {
        Image(systemName: RemoteProjectMarker.symbol)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .help(authority)
          .accessibilityLabel("Remote host \(authority)")
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(contextAccessibilityID)
  }
}
