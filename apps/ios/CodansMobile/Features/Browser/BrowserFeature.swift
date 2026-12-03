import CodansIPC
import ComposableArchitecture
import Foundation

/// The Mac's Project → Worktree → Tab → Pane tree as last streamed. The
/// selection itself is per scene (`@SceneStorage` in `WorkspaceView`), so
/// two windows can browse different places over the same model.
@Reducer
struct BrowserFeature {
  @ObservableState
  struct State: Equatable {
    var hierarchy: IPC.HierarchySummary?
    /// The worktree a first terminal is being opened in.
    var openingTerminalInWorktree: String?
    /// Why the last attempt to open one failed, by worktree.
    var openTerminalFailure: OpenTerminalFailure?
    /// A terminal just opened from here; the view goes to it and reports
    /// back with `openedTerminalHandled`.
    var openedTerminal: OpenedTerminal?
    /// Why the Mac refused the last change to a row (rename, pin, archive).
    var rowActionFailure: String?
    /// The worktrees the Mac is archiving for this device.
    var archivingWorktrees: Set<String> = []

    var projects: [IPC.ProjectSummary] { hierarchy?.projects ?? [] }

    func project(id: String?) -> IPC.ProjectSummary? {
      guard let id else { return nil }
      return projects.first { $0.id == id }
    }

    /// A worktree and the project that owns it.
    func worktree(id: String?) -> (project: IPC.ProjectSummary, worktree: IPC.WorktreeSummary)? {
      guard let id else { return nil }
      for project in projects {
        if let worktree = project.worktrees.first(where: { $0.id == id }) {
          return (project, worktree)
        }
      }
      return nil
    }

    /// Where a pane sits, for titles and breadcrumbs.
    func location(ofPane paneID: String) -> PaneLocation? {
      for project in projects {
        for worktree in project.worktrees {
          for tab in worktree.tabs {
            if let pane = tab.panes.first(where: { $0.id == paneID }) {
              return PaneLocation(project: project, worktree: worktree, tab: tab, pane: pane)
            }
          }
        }
      }
      return nil
    }
  }

  struct OpenedTerminal: Equatable {
    let worktreeID: String
    let paneID: String
  }

  struct OpenTerminalFailure: Equatable {
    let worktreeID: String
    let message: String
  }

  enum Action: Equatable {
    case eventReceived(IPC.EventFrame)
    /// The cached tree of the active Mac, shown until the first snapshot.
    case restored(IPC.HierarchySummary?)
    case reset
    /// Opens a first terminal in a worktree that has none: a new tab with
    /// a shell at the worktree's root.
    case newTerminalTapped(projectID: String, worktreeID: String)
    case newTerminalFinished(worktreeID: String, Result<String, RemoteFailure>)
    case openedTerminalHandled
    /// The Mac sidebar's Pin and Unpin, from a row's menu.
    case worktreePinSet(projectID: String, worktreeID: String, pinned: Bool)
    /// A new label for a worktree; its path and branch stay.
    case worktreeRenamed(projectID: String, worktreeID: String, name: String)
    /// The Mac sidebar's Archive, after the person confirmed it.
    case worktreeArchiveConfirmed(projectID: String, worktreeID: String)
    case worktreeArchiveFinished(worktreeID: String, RemoteFailure?)
    case rowActionFailed(RemoteFailure)
    case rowActionFailureDismissed
  }

  @Dependency(\.remoteClient) var remoteClient

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .eventReceived(let frame):
        switch frame.payload {
        case .snapshot(let snapshot):
          if let hierarchy = snapshot.hierarchy { state.hierarchy = hierarchy }
        case .hierarchyChanged(let hierarchy):
          state.hierarchy = hierarchy
        case .agentStatesChanged, .heartbeat, .unknown:
          break
        }
        return .none

      case .restored(let hierarchy):
        state.hierarchy = hierarchy
        return .none

      case .reset:
        state = State()
        return .none

      case .newTerminalTapped(let projectID, let worktreeID):
        guard state.openingTerminalInWorktree == nil else { return .none }
        state.openingTerminalInWorktree = worktreeID
        state.openTerminalFailure = nil
        // The worktree has no tab or pane to name; only its own IDs count.
        let location = PaneLocator(projectID: projectID, worktreeID: worktreeID, tabID: "", paneID: "")
        let createTab = remoteClient.createTab
        return .run { send in
          let paneID = try await createTab(location, nil)
          await send(.newTerminalFinished(worktreeID: worktreeID, .success(paneID)))
        } catch: { error, send in
          await send(.newTerminalFinished(worktreeID: worktreeID, .failure(RemoteFailure(error))))
        }

      case .newTerminalFinished(let worktreeID, .success(let paneID)):
        state.openingTerminalInWorktree = nil
        state.openedTerminal = OpenedTerminal(worktreeID: worktreeID, paneID: paneID)
        return .none

      case .newTerminalFinished(let worktreeID, .failure(let failure)):
        state.openingTerminalInWorktree = nil
        state.openTerminalFailure = OpenTerminalFailure(worktreeID: worktreeID, message: failure.message)
        return .none

      case .openedTerminalHandled:
        state.openedTerminal = nil
        return .none

      // Neither changes the tree here: the Mac's `hierarchyChanged` event
      // brings the new label, pin and order, so the list never shows a
      // change the Mac refused.
      case .worktreePinSet(let projectID, let worktreeID, let pinned):
        let setPinned = remoteClient.setWorktreePinned
        return .run { _ in
          try await setPinned(projectID, worktreeID, pinned)
        } catch: { error, send in
          await send(.rowActionFailed(RemoteFailure(error)))
        }

      case .worktreeRenamed(let projectID, let worktreeID, let name):
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, state.worktree(id: worktreeID)?.worktree.name != trimmed else { return .none }
        let rename = remoteClient.renameWorktree
        return .run { _ in
          try await rename(projectID, worktreeID, trimmed)
        } catch: { error, send in
          await send(.rowActionFailed(RemoteFailure(error)))
        }

      // The row stays until the Mac's `hierarchyChanged` event drops it.
      case .worktreeArchiveConfirmed(let projectID, let worktreeID):
        guard state.archivingWorktrees.insert(worktreeID).inserted else { return .none }
        let archive = remoteClient.archiveWorktree
        return .run { send in
          try await archive(projectID, worktreeID)
          await send(.worktreeArchiveFinished(worktreeID: worktreeID, nil))
        } catch: { error, send in
          await send(.worktreeArchiveFinished(worktreeID: worktreeID, RemoteFailure(error)))
        }

      case .worktreeArchiveFinished(let worktreeID, let failure):
        state.archivingWorktrees.remove(worktreeID)
        if let failure { state.rowActionFailure = failure.message }
        return .none

      case .rowActionFailed(let failure):
        state.rowActionFailure = failure.message
        return .none

      case .rowActionFailureDismissed:
        state.rowActionFailure = nil
        return .none
      }
    }
  }
}

struct PaneLocation: Equatable {
  let project: IPC.ProjectSummary
  let worktree: IPC.WorktreeSummary
  let tab: IPC.TabSummary
  let pane: IPC.PaneSummary

  /// A pane's own title, else its tab's, else its short handle.
  var paneTitle: String {
    pane.title ?? tab.title ?? pane.handle ?? "Pane"
  }

  var breadcrumb: String {
    "\(project.name) › \(worktree.name)"
  }
}
