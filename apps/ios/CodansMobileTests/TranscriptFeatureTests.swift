import CodansCore
import CodansIPC
import ComposableArchitecture
import Foundation
import Testing

@testable import CodansMobile

/// The chat reducer: a `reset` replaces what is shown, an `append` adds
/// to it, earlier pages go in above, and a stream that keeps ending gives
/// the pane back to its terminal.
@MainActor
struct TranscriptFeatureTests {
  private static let instance = UUID(uuidString: "00000000-0000-0000-0000-00000000BBBB")!

  private func makeState(isConnected: Bool = true) -> TranscriptFeature.State {
    TranscriptFeature.State(paneID: "A", isConnected: isConnected, instance: Self.instance)
  }

  nonisolated private static func item(_ id: String, _ kind: AgentTranscriptItem.Kind = .user) -> AgentTranscriptItem {
    AgentTranscriptItem(id: id, kind: kind, text: id)
  }

  private func frame(_ seq: Int, _ payload: IPC.AgentTranscriptPayload) -> IPC.AgentTranscriptFrame {
    IPC.AgentTranscriptFrame(seq: seq, payload: payload)
  }

  @Test
  func aResetShowsTheConversationAndAnAppendAddsToIt() async {
    let (frames, continuation) = AsyncThrowingStream<IPC.AgentTranscriptFrame, Error>.makeStream()
    let store = TestStore(initialState: makeState()) {
      TranscriptFeature()
    } withDependencies: {
      $0.remoteClient.attachTranscript = { _ in frames }
    }

    await store.send(.task) { $0.isAttached = true }
    continuation.yield(
      frame(
        1,
        .reset(
          IPC.AgentTranscriptSnapshot(
            state: .ready, agent: "claude-code", sessionID: "S1", items: [Self.item("a")], olderCursor: 40))))
    await store.receive(\.frameReceived) {
      $0.phase = .ready
      $0.items = [Self.item("a")]
      $0.sessionID = "S1"
      $0.olderCursor = 40
    }
    // A row already shown is not shown twice.
    continuation.yield(frame(2, .append([Self.item("a"), Self.item("b", .assistant)])))
    await store.receive(\.frameReceived) {
      $0.items = [Self.item("a"), Self.item("b", .assistant)]
    }
    continuation.yield(frame(3, .heartbeat))
    await store.receive(\.frameReceived)

    // `/clear`: a new session replaces everything.
    continuation.yield(frame(4, .reset(IPC.AgentTranscriptSnapshot(state: .waiting, sessionID: "S2"))))
    await store.receive(\.frameReceived) {
      $0.phase = .waiting
      $0.items = []
      $0.sessionID = "S2"
      $0.olderCursor = nil
    }
    await store.send(.connectionChanged(false)) {
      $0.isConnected = false
      $0.isAttached = false
    }
  }

  @Test
  func aPaneWithoutAConversationDoesNotOfferTheChat() async {
    let (frames, continuation) = AsyncThrowingStream<IPC.AgentTranscriptFrame, Error>.makeStream()
    let store = TestStore(initialState: makeState()) {
      TranscriptFeature()
    } withDependencies: {
      $0.remoteClient.attachTranscript = { _ in frames }
    }
    #expect(store.state.offersChat)

    await store.send(.task) { $0.isAttached = true }
    continuation.yield(frame(1, .reset(IPC.AgentTranscriptSnapshot(state: .unavailable, reason: "remoteHost"))))
    await store.receive(\.frameReceived) {
      $0.phase = .unavailable(reason: "remoteHost")
    }
    #expect(!store.state.offersChat)
    await store.send(.connectionChanged(false)) {
      $0.isConnected = false
      $0.isAttached = false
    }
  }

  @Test
  func anEarlierPageGoesInAbove() async {
    var state = makeState()
    state.phase = .ready
    state.items = [Self.item("c")]
    state.sessionID = "S1"
    state.olderCursor = 40
    state.isAttached = true
    let asked = LockIsolated<[String]>([])
    let store = TestStore(initialState: state) {
      TranscriptFeature()
    } withDependencies: {
      $0.remoteClient.readTranscript = { paneID, sessionID, before in
        asked.withValue { $0.append("\(paneID) \(sessionID ?? "-") \(before)") }
        return IPC.AgentTranscriptSnapshot(
          state: .ready, sessionID: "S1", items: [Self.item("a"), Self.item("b")], olderCursor: nil)
      }
    }

    await store.send(.loadOlderTapped) { $0.isLoadingOlder = true }
    await store.receive(\.olderLoaded) {
      $0.isLoadingOlder = false
      $0.items = [Self.item("a"), Self.item("b"), Self.item("c")]
      $0.olderCursor = nil
    }
    #expect(asked.value == ["A S1 40"])
    // At the top of the record there is nothing more to ask for.
    await store.send(.loadOlderTapped)
  }

  @Test
  func aPageOfASessionThePaneLeftIsDropped() async {
    var state = makeState()
    state.phase = .ready
    state.items = [Self.item("x")]
    state.sessionID = "S2"
    state.isLoadingOlder = true
    let store = TestStore(initialState: state) { TranscriptFeature() }

    await store.send(
      .olderLoaded(
        sessionID: "S1",
        .success(IPC.AgentTranscriptSnapshot(state: .ready, sessionID: "S1", items: [Self.item("a")])))
    ) {
      $0.isLoadingOlder = false
    }
  }

  @Test
  func aStreamThatKeepsEndingGivesThePaneBackToItsTerminal() async {
    let clock = TestClock()
    let store = TestStore(initialState: makeState()) {
      TranscriptFeature()
    } withDependencies: {
      $0.remoteClient.attachTranscript = { _ in throw RemoteFailure(.unsupported, "unknown method") }
      $0.continuousClock = clock
    }

    await store.send(.task) { $0.isAttached = true }
    for failures in 1...TranscriptFeature.maxAttachRetries {
      await store.receive(\.streamEnded) {
        $0.isAttached = false
        $0.attachFailures = failures
      }
      await clock.advance(by: TerminalStreamFeature.retryDelay(afterFailures: failures))
      await store.receive(\.retryAttach) { $0.isAttached = true }
    }
    await store.receive(\.streamEnded) {
      $0.isAttached = false
      $0.attachFailures = TranscriptFeature.maxAttachRetries + 1
      $0.phase = .failed
    }
    #expect(!store.state.offersChat)
  }

  @Test
  func rowsJoinAToolCallWithItsResult() {
    let call = AgentTranscriptItem(id: "2#0", kind: .toolCall, toolUseID: "t1", toolName: "Bash", toolSummary: "ls")
    let result = AgentTranscriptItem(id: "3#0", kind: .toolResult, text: "a\nb", toolUseID: "t1")
    let orphan = AgentTranscriptItem(id: "0#0", kind: .toolResult, text: "earlier", toolUseID: "t0")
    let pending = AgentTranscriptItem(id: "4#0", kind: .toolCall, toolUseID: "t2", toolName: "Read")
    let newer = AgentTranscriptItem(id: "5#0", kind: AgentTranscriptItem.Kind.notice, text: "Interrupted")
    let rows = TranscriptRow.rows(from: [orphan, Self.item("1#0"), call, result, pending, newer])

    #expect(rows.map(\.id) == ["0#0", "1#0", "2#0", "4#0", "5#0"])
    #expect(rows[0].content == .tool(call: nil, result: orphan))
    #expect(rows[2].content == .tool(call: call, result: result))
    #expect(rows[3].content == .tool(call: pending, result: nil))
    #expect(rows[4].content == .notice("Interrupted"))
  }

  @Test
  func diffLinesAreClassified() {
    let lines = TranscriptDiff.lines("@@ -1,2 +1,2 @@\n context\n-old\n+new")
    #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added])
  }
}
