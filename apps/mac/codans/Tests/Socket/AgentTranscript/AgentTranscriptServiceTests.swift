import Foundation
import Testing

@testable import Codans
@testable import CodansCore
@testable import CodansIPC

/// `agent.attachTranscript` / `agent.readTranscript` against a throwaway
/// `~/.claude`: which pane gets a conversation, what the stream sends as
/// the record grows, and what happens when the agent changes session.
@MainActor
struct AgentTranscriptServiceTests {
  private static let sessionA = "11111111-1111-4111-8111-111111111111"
  private static let sessionB = "22222222-2222-4222-8222-222222222222"
  private static let cwd = "/work/repo"

  // MARK: - Resolution

  @Test
  func aRemoteProjectHasNoConversation() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let context = PaneAgentContext(agent: .claudeCode, isRemote: true, cwd: Self.cwd, processIDs: [100])
    #expect(AgentTranscriptReader.resolve(context, home: fixture.home) == .unavailable(.remoteHost))
  }

  @Test
  func anotherAgentIsUnsupported() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let context = PaneAgentContext(agent: .codex, isRemote: false, cwd: Self.cwd, processIDs: [100])
    #expect(AgentTranscriptReader.resolve(context, home: fixture.home) == .unavailable(.unsupportedAgent))
  }

  @Test
  func aPlainShellHasNoAgentEvenWithRecordsInItsDirectory() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeTranscript(sessionID: Self.sessionA, lines: [Self.userLine("old")])
    let context = PaneAgentContext(agent: nil, isRemote: false, cwd: Self.cwd, processIDs: [7])
    #expect(AgentTranscriptReader.resolve(context, home: fixture.home) == .unavailable(.noAgent))
  }

  @Test
  func anUnboundPaneRunningClaudeResolvesByProcess() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    let url = try fixture.writeTranscript(sessionID: Self.sessionA, lines: [Self.userLine("hi")])
    let context = PaneAgentContext(agent: nil, isRemote: false, cwd: Self.cwd, processIDs: [100])
    #expect(
      AgentTranscriptReader.resolve(context, home: fixture.home) == .ready(sessionID: Self.sessionA, transcript: url))
  }

  @Test
  func claudeBeforeItsFirstPromptIsWaiting() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    let context = PaneAgentContext(agent: .claudeCode, isRemote: false, cwd: Self.cwd, processIDs: [100])
    #expect(AgentTranscriptReader.resolve(context, home: fixture.home) == .waiting(sessionID: Self.sessionA))
  }

  // MARK: - Stream

  @Test
  func unknownPaneIsNotFound() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let result = fixture.service.attach(.init(paneID: PaneID()), caller: "a")
    guard case .failure(.notFound(let kind, _)) = result else {
      Issue.record("expected notFound, got \(result)")
      return
    }
    #expect(kind == "pane")
  }

  @Test
  func aCallerCanOnlyHoldSoManyStreams() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    var held: [AgentTranscriptSession] = []
    for _ in 0..<AgentTranscriptService.perCallerLimit {
      held.append(try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get())
    }
    guard case .failure(.overloaded) = fixture.service.attach(.init(paneID: fixture.paneID), caller: "a") else {
      Issue.record("expected overloaded")
      return
    }
    // Another caller is not affected, and an ended stream frees its slot.
    _ = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "b").get()
    held[0].end()
    _ = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get()
  }

  @Test
  func theStreamSendsTheRecordThenWhatIsAppended() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    let url = try fixture.writeTranscript(
      sessionID: Self.sessionA, lines: [Self.userLine("first"), Self.assistantLine("answer")])
    let session = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get()

    let first = try #require(await session.next())
    guard case .reset(let snapshot) = first.payload else {
      Issue.record("expected reset, got \(first.payload)")
      return
    }
    #expect(first.seq == 1)
    #expect(snapshot.state == .ready)
    #expect(snapshot.sessionID == Self.sessionA)
    #expect(snapshot.agent == "claude-code")
    #expect(snapshot.items.map(\.text) == ["first", "answer"])
    #expect(snapshot.olderCursor == nil)

    try Self.append(Self.userLine("second"), to: url)
    let second = try #require(await session.next())
    guard case .append(let items) = second.payload else {
      Issue.record("expected append, got \(second.payload)")
      return
    }
    #expect(second.seq == 2)
    #expect(items.map(\.text) == ["second"])
    session.end()
  }

  @Test
  func aNewSessionInThePaneResetsTheStream() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    try fixture.writeTranscript(sessionID: Self.sessionA, lines: [Self.userLine("before clear")])
    let session = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get()
    _ = try #require(await session.next())

    // `/clear`: the same process opens a new session with a new record.
    try fixture.writeSession(pid: 100, sessionID: Self.sessionB)
    try fixture.writeTranscript(sessionID: Self.sessionB, lines: [Self.userLine("after clear")])
    let frame = try #require(await session.next())
    guard case .reset(let snapshot) = frame.payload else {
      Issue.record("expected reset, got \(frame.payload)")
      return
    }
    #expect(snapshot.sessionID == Self.sessionB)
    #expect(snapshot.items.map(\.text) == ["after clear"])
    session.end()
  }

  @Test
  func aWaitingPaneBecomesReadyWithItsFirstPrompt() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    let session = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get()
    let first = try #require(await session.next())
    guard case .reset(let waiting) = first.payload else {
      Issue.record("expected reset, got \(first.payload)")
      return
    }
    #expect(waiting.state == .waiting)

    try fixture.writeTranscript(sessionID: Self.sessionA, lines: [Self.userLine("hello")])
    let second = try #require(await session.next())
    guard case .reset(let ready) = second.payload else {
      Issue.record("expected reset, got \(second.payload)")
      return
    }
    #expect(ready.state == .ready)
    #expect(ready.items.map(\.text) == ["hello"])
    session.end()
  }

  @Test
  func theStreamEndsWhenThePaneIsClosed() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let session = try fixture.service.attach(.init(paneID: fixture.paneID), caller: "a").get()
    _ = try #require(await session.next())
    fixture.box.context = nil
    #expect(await session.next() == nil)
    #expect(fixture.service.activeCount == 0)
  }

  // MARK: - Read

  @Test
  func readPagesBackwardsThroughTheRecord() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    try fixture.writeTranscript(sessionID: Self.sessionA, lines: (1...5).map { Self.userLine("m\($0)") })

    let newest = try await fixture.service.read(.init(paneID: fixture.paneID, limit: 2))
    #expect(newest.items.map(\.text) == ["m4", "m5"])
    let cursor = try #require(newest.olderCursor)

    let older = try await fixture.service.read(
      .init(paneID: fixture.paneID, sessionID: Self.sessionA, before: cursor, limit: 10))
    #expect(older.items.map(\.text) == ["m1", "m2", "m3"])
    #expect(older.olderCursor == nil)
  }

  @Test
  func readForAnotherSessionIsAConflict() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.writeSession(pid: 100, sessionID: Self.sessionA)
    try fixture.writeTranscript(sessionID: Self.sessionA, lines: [Self.userLine("hi")])
    await #expect(throws: IPCError.self) {
      _ = try await fixture.service.read(.init(paneID: fixture.paneID, sessionID: Self.sessionB, before: 10))
    }
  }

  // MARK: - Fixture

  @MainActor
  final class ContextBox {
    var context: PaneAgentContext?
    init(_ context: PaneAgentContext?) { self.context = context }
  }

  @MainActor
  struct Fixture {
    let home: URL
    let paneID = PaneID()
    let box: ContextBox
    let service: AgentTranscriptService

    init() throws {
      // Resolved, so the record's URL compares equal however it is built.
      let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("claude-home-\(UUID().uuidString)").resolvingSymlinksInPath()
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent(".claude/sessions"), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
      self.home = home
      let box = ContextBox(
        PaneAgentContext(agent: .claudeCode, isRemote: false, cwd: AgentTranscriptServiceTests.cwd, processIDs: [100]))
      self.box = box
      let paneID = paneID
      service = AgentTranscriptService(
        dependencies: AgentTranscriptService.Dependencies(
          context: { $0 == paneID ? box.context : nil },
          home: home,
          pollInterval: .milliseconds(5),
          resolveEvery: 1,
          heartbeatEvery: 100_000))
    }

    func cleanUp() {
      try? FileManager.default.removeItem(at: home)
    }

    func writeSession(pid: Int32, sessionID: String) throws {
      let json = #"{"pid":\#(pid),"sessionId":"\#(sessionID)","cwd":"\#(AgentTranscriptServiceTests.cwd)"}"#
      try Data(json.utf8).write(to: home.appendingPathComponent(".claude/sessions/\(pid).json"))
    }

    @discardableResult
    func writeTranscript(sessionID: String, lines: [String]) throws -> URL {
      let directory = home.appendingPathComponent(".claude/projects")
        .appendingPathComponent(ClaudeSessionLocator.projectDirName(for: AgentTranscriptServiceTests.cwd))
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let url = directory.appendingPathComponent("\(sessionID).jsonl")
      try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
      return url
    }
  }

  private static func append(_ line: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((line + "\n").utf8))
  }

  private static func userLine(_ text: String) -> String {
    #"{"type":"user","uuid":"\#(UUID().uuidString)","message":{"role":"user","content":"\#(text)"}}"#
  }

  private static func assistantLine(_ text: String) -> String {
    let uuid = UUID().uuidString
    return
      #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
  }
}
