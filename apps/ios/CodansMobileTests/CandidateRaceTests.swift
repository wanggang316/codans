import Foundation
import Testing
import os

@testable import CodansMobile

/// The race that keeps a stale Bonjour record from holding up the live one.
struct CandidateRaceTests {
  private struct Refused: Error {}
  private struct TimedOut: Error {}
  private struct Empty: Error {}

  @Test
  func liveCandidateDoesNotWaitForAStaleOne() async throws {
    let started = ContinuousClock.now
    let winner = try await CandidateRace.first(
      of: ["stale", "live"],
      empty: Empty(),
      attempt: { candidate -> String in
        // A stale record never answers: it runs into its handshake budget.
        if candidate == "stale" {
          try await Task.sleep(for: .seconds(5))
          throw TimedOut()
        }
        try await Task.sleep(for: .milliseconds(50))
        return candidate
      },
      discard: { _ in }
    )
    #expect(winner == "live")
    #expect(ContinuousClock.now - started < .seconds(2))
  }

  @Test
  func aRefusalIsReportedOverATimeout() async {
    await #expect(throws: Refused.self) {
      _ = try await CandidateRace.first(
        of: [0, 1],
        empty: Empty(),
        attempt: { candidate -> Int in
          if candidate == 0 { throw Refused() }
          try await Task.sleep(for: .milliseconds(50))
          throw TimedOut()
        },
        discard: { _ in },
        prefers: { $0 is Refused }
      )
    }
  }

  @Test
  func aSuccessAfterTheWinnerIsDiscarded() async throws {
    let discarded = OSAllocatedUnfairLock<[Int]>(initialState: [])
    let gate = AsyncStream<Void>.makeStream()
    let winner = try await CandidateRace.first(
      of: [0, 1],
      empty: Empty(),
      attempt: { candidate -> Int in
        guard candidate == 1 else { return candidate }
        // Ignores cancellation, as a handshake that completes anyway does.
        await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
        return candidate
      },
      discard: { value in
        discarded.withLock { $0.append(value) }
        gate.continuation.finish()
      }
    )
    #expect(winner == 0)
    for await _ in gate.stream {}
    #expect(discarded.withLock { $0 } == [1])
  }

  @Test
  func noCandidatesThrowsTheEmptyError() async {
    await #expect(throws: Empty.self) {
      _ = try await CandidateRace.first(
        of: [Int](), empty: Empty(), attempt: { $0 }, discard: { _ in })
    }
  }
}
