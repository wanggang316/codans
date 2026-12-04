import CodansCore
import ComposableArchitecture
import Foundation

/// Hands each change of the Back / Forward stacks to `NavigationHistoryStore`
/// so they survive a restart (ADR 0011). The app wires the live store at
/// `Store` construction; the default drops the change.
nonisolated struct NavigationHistoryClient: Sendable {
  var record: @MainActor @Sendable (NavigationHistory) -> Void
}

extension NavigationHistoryClient: DependencyKey {
  static let liveValue = NavigationHistoryClient(record: { _ in })
  static let testValue = NavigationHistoryClient(record: { _ in })

  @MainActor
  static func live(store: NavigationHistoryStore) -> NavigationHistoryClient {
    NavigationHistoryClient(record: { [weak store] history in store?.record(history) })
  }
}

extension DependencyValues {
  var navigationHistoryClient: NavigationHistoryClient {
    get { self[NavigationHistoryClient.self] }
    set { self[NavigationHistoryClient.self] = newValue }
  }
}

extension NavigationHistory {
  /// The persisted form of the state's stacks. A selection without a
  /// Worktree cannot be landed on, so it is not kept.
  init(_ state: RootFeature.State) {
    self.init(
      back: state.navigationHistoryBack.compactMap(Entry.init),
      forward: state.navigationHistoryForward.compactMap(Entry.init)
    )
  }
}

extension NavigationHistory.Entry {
  init?(_ selection: HierarchySelection) {
    guard let worktreeID = selection.worktreeID else { return nil }
    self.init(projectID: selection.projectID, worktreeID: worktreeID)
  }
}

extension HierarchySelection {
  init(_ entry: NavigationHistory.Entry) {
    self.init(projectID: entry.projectID, worktreeID: entry.worktreeID)
  }
}

extension RootFeature.State {
  /// Seeds the stacks from a persisted history at launch.
  mutating func restoreNavigationHistory(_ history: NavigationHistory) {
    let capped = history.capped()
    navigationHistoryBack = capped.back.map(HierarchySelection.init)
    navigationHistoryForward = capped.forward.map(HierarchySelection.init)
  }
}
