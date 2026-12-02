import os

/// A checked continuation that only the first resume reaches.
///
/// Some framework callbacks can fire more than once for one request (for
/// example `URLSessionWebSocketTask.sendPing`'s pong handler, which can
/// report an error again when the task is cancelled). A second resume of a
/// checked continuation traps the process, so callers that bridge such a
/// callback resume through this type instead.
public struct ResumeOnce<T: Sendable>: Sendable {
  private let continuation: CheckedContinuation<T, Error>
  private let resumed = OSAllocatedUnfairLock(initialState: false)

  public init(_ continuation: CheckedContinuation<T, Error>) {
    self.continuation = continuation
  }

  /// Resumes the continuation on the first call. Returns `false` and does
  /// nothing on every later call.
  @discardableResult
  public func resume(with result: Result<T, Error>) -> Bool {
    let isFirst = resumed.withLock { done in
      defer { done = true }
      return !done
    }
    guard isFirst else { return false }
    continuation.resume(with: result)
    return true
  }
}
