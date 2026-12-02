import Foundation
import Testing

@testable import CodansRemote

struct ResumeOnceTests {
  private struct Boom: Error {}

  @Test
  func onlyTheFirstResumeTakesEffect() async throws {
    let value = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Int, Error>) in
      let once = ResumeOnce(continuation)
      #expect(once.resume(with: .success(1)))
      // A second resume of a checked continuation traps; it must be dropped.
      #expect(!once.resume(with: .failure(Boom())))
      #expect(!once.resume(with: .success(2)))
    }
    #expect(value == 1)
  }

  @Test
  func aFirstFailureIsThrown() async {
    await #expect(throws: Boom.self) {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        let once = ResumeOnce(continuation)
        once.resume(with: .failure(Boom()))
        once.resume(with: .success(()))
      }
    }
  }
}
