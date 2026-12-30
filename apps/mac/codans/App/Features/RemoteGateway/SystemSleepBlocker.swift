import Foundation

/// Keeps the Mac from idle sleep while held. The display may still sleep,
/// and closing the lid or choosing Sleep still puts the Mac to sleep: only
/// the idle timer is held off, which is what makes a Mac left on a desk
/// unreachable from a phone.
///
/// A pair of closures rather than a protocol so tests count the calls
/// without touching the power assertion.
@MainActor
struct SystemSleepBlocker {
  let begin: () -> Void
  let end: () -> Void

  /// Backed by `ProcessInfo` activity, which takes a
  /// `PreventUserIdleSystemSleep` power assertion (visible in
  /// `pmset -g assertions`) and releases it with the process.
  static func processActivity(
    reason: String = "Codans Remote Access is keeping this Mac reachable for paired devices"
  ) -> SystemSleepBlocker {
    let box = ActivityBox()
    return SystemSleepBlocker(
      begin: {
        guard box.token == nil else { return }
        box.token = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: reason)
      },
      end: {
        guard let token = box.token else { return }
        ProcessInfo.processInfo.endActivity(token)
        box.token = nil
      }
    )
  }

  @MainActor
  private final class ActivityBox {
    var token: NSObjectProtocol?
  }
}
