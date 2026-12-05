import CodansCore
import Foundation
import os.log

/// `@MainActor` owner of `<AppDirectories.stateDirectory>/navigation-history.json`
/// (ADR 0011). Single writer for the file, the same pattern as
/// `NotificationStore`: atomic-rename writes, a trailing debounce after each
/// change, and `flush()` on quit.
@MainActor
final class NavigationHistoryStore {
  /// The history as last loaded or recorded, capped.
  private(set) var history: NavigationHistory

  private let fileURL: URL
  private let debounceWindow: Duration
  /// False when the file was unreadable and could not be backed up; saves
  /// are then dropped so the original survives.
  private var persistenceEnabled = true
  private var pendingSaveTask: Task<Void, Never>?
  /// True from a change until a write of it succeeds, so `flush()` on quit
  /// retries a debounced write that failed.
  private var hasUnsavedChanges = false
  private let logger = Logger(
    subsystem: "com.gumpw.codans.persistence",
    category: "navigation-history"
  )

  static let debounceWindow: Duration = .milliseconds(500)

  init(
    fileURL: URL = NavigationHistoryFile.defaultURL(),
    debounceWindow: Duration = NavigationHistoryStore.debounceWindow
  ) {
    self.fileURL = fileURL
    self.debounceWindow = debounceWindow
    switch NavigationHistoryFile.load(from: fileURL) {
    case .loaded(let history):
      self.history = history
    case .locked:
      self.history = .empty
      persistenceEnabled = false
      logger.error("navigation-history.json is unreadable and could not be backed up; history is not saved")
    }
  }

  /// Replaces the history and schedules a debounced write.
  func record(_ history: NavigationHistory) {
    let capped = history.capped()
    guard capped != self.history else { return }
    self.history = capped
    hasUnsavedChanges = true
    scheduleSave()
  }

  /// Cancels a pending debounced write and writes the current history now.
  func flush() {
    pendingSaveTask?.cancel()
    pendingSaveTask = nil
    guard persistenceEnabled, hasUnsavedChanges else { return }
    save(history)
  }

  private func scheduleSave() {
    pendingSaveTask?.cancel()
    guard persistenceEnabled else { return }
    let snapshot = history
    pendingSaveTask = Task { [weak self] in
      let window = self?.debounceWindow ?? Self.debounceWindow
      try? await Task.sleep(for: window)
      guard !Task.isCancelled, let self else { return }
      self.pendingSaveTask = nil
      self.save(snapshot)
    }
  }

  private func save(_ history: NavigationHistory) {
    do {
      try NavigationHistoryFile.save(history, to: fileURL)
      // A newer change may have landed while this snapshot waited.
      if history == self.history { hasUnsavedChanges = false }
    } catch {
      // Keep the existing file; the next change or `flush()` retries.
      logger.error("Failed to save navigation history: \(String(describing: error), privacy: .public)")
    }
  }
}
