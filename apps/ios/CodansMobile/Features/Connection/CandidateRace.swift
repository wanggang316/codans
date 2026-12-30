import Foundation
import os

/// Tries every candidate at once and answers with the first that succeeds.
///
/// Discovery often hands back more than one endpoint for a gateway: mDNS
/// keeps a stale advertisement next to the live one after the Mac app
/// relaunches. A stale endpoint never answers, so trying candidates one
/// after another makes the live one wait out the stale one's whole budget.
/// Raced, the live one wins in the time its own handshake takes.
nonisolated enum CandidateRace {
  private struct State<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Error>?
    var remaining: Int
    var preferredError: Error?
    var lastError: Error?
  }

  /// - Parameters:
  ///   - attempt: one candidate's try. Runs concurrently with the others.
  ///   - discard: called with a success that arrived after another won, so
  ///     its connection can be closed.
  ///   - prefers: an error worth reporting over the others when every
  ///     candidate fails (a refusal is a live gateway's answer; a timeout
  ///     next to it is only a stale record).
  /// - Throws: `empty` without candidates; otherwise the preferred error,
  ///   or the last one, once every candidate has failed.
  static func first<Candidate: Sendable, Value: Sendable>(
    of candidates: [Candidate],
    empty: Error,
    attempt: @escaping @Sendable (Candidate) async throws -> Value,
    discard: @escaping @Sendable (Value) async -> Void,
    prefers: @escaping @Sendable (Error) -> Bool = { _ in false }
  ) async throws -> Value {
    guard !candidates.isEmpty else { throw empty }
    let state = OSAllocatedUnfairLock(initialState: State<Value>(remaining: candidates.count))
    let tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
    let cancelAll: @Sendable () -> Void = {
      for task in tasks.withLock({ $0 }) { task.cancel() }
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
        state.withLock { $0.continuation = continuation }
        let started = candidates.map { candidate in
          Task {
            do {
              let value = try await attempt(candidate)
              let winner = state.withLock { state -> CheckedContinuation<Value, Error>? in
                defer { state.continuation = nil }
                return state.continuation
              }
              if let winner {
                winner.resume(returning: value)
                cancelAll()
              } else {
                await discard(value)
              }
            } catch {
              let finished = state.withLock { state -> (CheckedContinuation<Value, Error>, Error)? in
                state.remaining -= 1
                if prefers(error) { state.preferredError = error }
                state.lastError = error
                guard state.remaining == 0, let continuation = state.continuation else { return nil }
                state.continuation = nil
                return (continuation, state.preferredError ?? error)
              }
              finished?.0.resume(throwing: finished?.1 ?? error)
            }
          }
        }
        tasks.withLock { $0 = started }
        if Task.isCancelled { cancelAll() }
      }
    } onCancel: {
      cancelAll()
      state.withLock { state -> CheckedContinuation<Value, Error>? in
        defer { state.continuation = nil }
        return state.continuation
      }?.resume(throwing: CancellationError())
    }
  }
}

/// Which paired Macs multiplex (D73), remembered across launches so the
/// next session opens straight on the multiplexed connection instead of
/// first opening a plain one to ask.
nonisolated enum MuxMemory {
  private static let key = "remote.muxGateways"

  static func contains(_ id: UUID) -> Bool {
    (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id.uuidString)
  }

  static func remember(_ id: UUID) {
    var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
    guard !ids.contains(id.uuidString) else { return }
    ids.append(id.uuidString)
    UserDefaults.standard.set(ids, forKey: key)
  }

  static func forget(_ id: UUID) {
    var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
    guard ids.contains(id.uuidString) else { return }
    ids.removeAll { $0 == id.uuidString }
    UserDefaults.standard.set(ids, forKey: key)
  }
}
