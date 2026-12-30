import CodansCore
import Foundation

/// The Archive flow for a worktree, in the one order every caller needs:
/// stop its run scripts, run the project's archive script, then hide the
/// worktree. The sidebar and `hierarchy.archiveWorktree` (a paired device,
/// D79) both run it, so an archive from the phone leaves the Mac in the
/// state an archive from the sidebar does.
@MainActor
enum WorktreeArchiveLifecycle {
  /// - Parameters:
  ///   - script: The project's archive script, or nil when it has none.
  ///   - scriptFinished: Called after the script ends, before the worktree
  ///     is hidden, so a caller can show the phase.
  static func run(
    worktreeID: WorktreeID,
    projectID: ProjectID,
    script: String?,
    client: HierarchyClient,
    scriptFinished: @MainActor @Sendable () async -> Void = {}
  ) async throws {
    // Tear down executing run scripts first: archive only suspends pane
    // daemons (soft-hide keeps panes for restore), which would hang up a
    // running script's pty instead of interrupting it — and a dev server
    // holding a port must not outlive its hidden worktree.
    client.stopAllScripts(worktreeID)
    if let script {
      await client.runWorktreeLifecycleScript(worktreeID, projectID, script, "Archive")
      await scriptFinished()
    }
    try client.setWorktreeArchived(worktreeID, true)
  }
}

extension Settings {
  /// A project's lifecycle script (archive, delete) as a command to run,
  /// or nil when none is set or it is blank.
  func lifecycleScriptCommand(
    projectID: ProjectID,
    _ script: KeyPath<GitProjectSettings, ScriptDefinition?>
  ) -> String? {
    guard let command = projects[projectID]?.git?[keyPath: script]?.command else { return nil }
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
