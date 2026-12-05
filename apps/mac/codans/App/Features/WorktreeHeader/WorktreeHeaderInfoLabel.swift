import CodansCore
import ComposableArchitecture
import SwiftUI

/// Leading cluster in the worktree detail toolbar. Mirrors the sidebar
/// Worktree row's identity surface so the two read as the same record:
/// the same `WorktreeRowIcon` (PR-state aware, role tint, rollup overlay,
/// unread bell override) plus a two-row content stack — row 1 is the
/// current branch (click target for the branch popover), row 2 is the
/// worktree name + project name as caption context.
///
/// The PR number badge and `+N −M` diff stats deliberately do not appear
/// here: the titlebar status bar (`StatusPullRequestView`) already owns
/// both — duplicating them in the leading toolbar item would just
/// repeat the same #NN twice across the title row.
struct WorktreeHeaderInfoLabel: View {
  let worktree: Worktree
  let project: Project
  let gitPlatformStore: StoreOf<GitPlatformFeature>
  let branchSwitcherStore: StoreOf<BranchSwitcherFeature>

  @State private var isBranchRowHovered = false

  var body: some View {
    WorktreeIdentityLabel(
      identity: identity,
      worktreeID: worktree.id,
      snapshot: gitPlatformStore.snapshots[worktree.id],
      gitPlatformKind: gitPlatformStore.state.gitPlatformKind(for: worktree.id)
    ) {
      branchRowButton
        .popover(
          isPresented: Binding(
            get: { branchSwitcherStore.isPopoverOpen },
            set: { newValue in
              if !newValue {
                branchSwitcherStore.send(.popoverDismissed)
              }
            }
          ),
          arrowEdge: .bottom
        ) {
          BranchSwitcherView(store: branchSwitcherStore)
        }
    }
  }

  private var identity: WorktreeIdentity { WorktreeIdentity(worktree: worktree, project: project) }

  private var isMainCheckout: Bool { worktree.path == project.rootPath }

  // MARK: - Row 1: branch (click target)

  @ViewBuilder
  private var branchRowButton: some View {
    // A folder root or a Workspace group has no branch and no repository to
    // list branches from, so its headline is not a popover target.
    if !identity.hasBranch {
      branchRowContent
        .accessibilityIdentifier("worktree_header.branch_text")
        .accessibilityLabel(branchTitle)
    } else {
      Button {
        branchSwitcherStore.send(.popoverTapped)
      } label: {
        branchRowContent
      }
      .buttonStyle(.plain)
      .onHover { isBranchRowHovered = $0 }
      .accessibilityIdentifier("worktree_header.branch_button")
      .accessibilityLabel("Branch \(branchTitle)")
    }
  }

  private var branchRowContent: some View {
    HStack(spacing: 4) {
      Text(branchTitle)
        .font(.headline)
        .lineLimit(1)
        .accessibilityIdentifier("worktree_header.branch_text")
      if worktree.isPinned && !isMainCheckout {
        Image(systemName: "pin.fill")
          .font(.caption2)
          .foregroundStyle(.orange)
          .accessibilityLabel("Pinned")
      }
      trailingAffordance
        .frame(width: 12, alignment: .center)
    }
    .contentShape(Rectangle())
  }

  /// Trailing slot is fixed at 12pt regardless of state so the branch text
  /// doesn't shift horizontally as the user hovers in/out. Hover affordance
  /// is now chevron-only (the prior underline was dropped) — when the row
  /// is neither hovered nor switching, the slot holds an empty `Color.clear`
  /// placeholder so layout stays stable. `Color.clear` is preferred over
  /// `.opacity(0)` because the latter still consumes hit-test area and a11y.
  @ViewBuilder
  private var trailingAffordance: some View {
    if branchSwitcherStore.isSwitching {
      ProgressView()
        .controlSize(.mini)
        .accessibilityIdentifier("worktree_header.switching_spinner")
        .accessibilityLabel("Switching")
    } else if isBranchRowHovered {
      Image(systemName: "chevron.down")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    } else {
      Color.clear
        .accessibilityHidden(true)
    }
  }

  private var branchTitle: String { identity.headline }
}
