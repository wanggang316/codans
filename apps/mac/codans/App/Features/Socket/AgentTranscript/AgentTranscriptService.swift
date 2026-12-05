import CodansCore
import CodansIPC
import Foundation
import os

/// What the app knows about a pane that decides whether its agent's
/// conversation can be read.
nonisolated struct PaneAgentContext: Equatable, Sendable {
  /// The agent the pane is bound to, if any.
  var agent: AgentKind?
  /// The pane's project lives on another host.
  var isRemote: Bool
  var cwd: String
  /// The processes of the pane's foreground job. Empty when the app has
  /// not sampled the pane.
  var processIDs: Set<Int32>
}

/// Where a pane's conversation is, at one moment.
nonisolated enum AgentTranscriptResolution: Equatable, Sendable {
  case ready(sessionID: String, transcript: URL)
  /// The agent runs but its record does not exist yet.
  case waiting(sessionID: String?)
  case unavailable(IPC.AgentTranscriptUnavailableReason)

  var sessionID: String? {
    switch self {
    case .ready(let sessionID, _): return sessionID
    case .waiting(let sessionID): return sessionID
    case .unavailable: return nil
    }
  }
}

/// Pure steps of `agent.attachTranscript` / `agent.readTranscript`: they
/// touch only the file system, so they run off the main actor.
nonisolated enum AgentTranscriptReader {
  static let defaultLimit = 80
  static let maxLimit = 400

  static func clampedLimit(_ limit: Int?) -> Int {
    min(max(limit ?? defaultLimit, 1), maxLimit)
  }

  /// Only Claude Code keeps a record this build reads. A pane the app has
  /// not bound to an agent still resolves when one of its processes is a
  /// Claude Code session (the user typed `claude` at a shell prompt).
  static func resolve(_ context: PaneAgentContext, home: URL) -> AgentTranscriptResolution {
    if context.isRemote { return .unavailable(.remoteHost) }
    if let agent = context.agent, agent != .claudeCode { return .unavailable(.unsupportedAgent) }
    let located = ClaudeSessionLocator.locate(
      processIDs: context.processIDs, cwd: context.cwd, home: home, guess: context.agent == .claudeCode)
    guard let located else {
      return context.agent == .claudeCode ? .waiting(sessionID: nil) : .unavailable(.noAgent)
    }
    guard let transcript = located.transcript else { return .waiting(sessionID: located.sessionID) }
    return .ready(sessionID: located.sessionID, transcript: transcript)
  }

  struct Snapshot: Equatable, Sendable {
    var snapshot: IPC.AgentTranscriptSnapshot
    /// Where the stream continues reading. Nil unless `ready`.
    var endOffset: UInt64?
  }

  /// The page of `resolution` that ends at `before` (the newest when nil).
  static func snapshot(
    _ resolution: AgentTranscriptResolution, agent: AgentKind?, limit: Int, before: UInt64? = nil
  ) -> Snapshot {
    switch resolution {
    case .unavailable(let reason):
      return Snapshot(
        snapshot: IPC.AgentTranscriptSnapshot(state: .unavailable, reason: reason.rawValue, agent: agent?.rawValue))
    case .waiting(let sessionID):
      return Snapshot(
        snapshot: IPC.AgentTranscriptSnapshot(
          state: .waiting, agent: (agent ?? .claudeCode).rawValue, sessionID: sessionID))
    case .ready(let sessionID, let transcript):
      let agentName = (agent ?? .claudeCode).rawValue
      guard
        let page = AgentTranscriptFile.readTail(
          at: transcript, before: before, minItems: limit, decode: { ClaudeTranscriptDecoder.items(fromLine: $0) })
      else {
        // The record went away between finding it and reading it.
        return Snapshot(
          snapshot: IPC.AgentTranscriptSnapshot(state: .waiting, agent: agentName, sessionID: sessionID))
      }
      // A page that found nothing and did not move would be asked for
      // again forever.
      let stuck = page.items.isEmpty && before.map { page.startOffset >= $0 } == true
      return Snapshot(
        snapshot: IPC.AgentTranscriptSnapshot(
          state: .ready, agent: agentName, sessionID: sessionID, items: page.items,
          olderCursor: page.hasOlder && !stuck ? Int(page.startOffset) : nil),
        endOffset: page.endOffset)
    }
  }
}

/// Server side of `agent.attachTranscript` and `agent.readTranscript`:
/// shows a pane's agent conversation as rows, read from the agent's own
/// session record, so a phone can draw a chat instead of a terminal.
///
/// Nothing here writes: not the record, not the pane. The pane stays a
/// terminal on the Mac; input goes the terminal's way.
@MainActor
final class AgentTranscriptService {
  static let totalLimit = 32
  static let perCallerLimit = 8

  struct Dependencies {
    /// Nil when the pane does not exist.
    var context: @MainActor (PaneID) -> PaneAgentContext?
    var home: URL = ClaudeSessionLocator.defaultHome
    var clock: any Clock<Duration> = ContinuousClock()
    var pollInterval: Duration = .milliseconds(250)
    /// Polls between two looks at which session the pane has open.
    var resolveEvery = 4
    /// Quiet polls before a heartbeat.
    var heartbeatEvery = 120
  }

  let dependencies: Dependencies
  private var active: [ObjectIdentifier: (session: WeakSession, caller: String)] = [:]
  private let logger = Logger(subsystem: "com.gumpw.codans.remote", category: "transcript")

  private struct WeakSession {
    weak var value: AgentTranscriptSession?
  }

  init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  var activeCount: Int {
    active = active.filter { $0.value.session.value != nil }
    return active.count
  }

  func attach(
    _ request: IPC.AgentAttachTranscriptRequest, caller: String
  ) -> Result<AgentTranscriptSession, IPCError> {
    guard dependencies.context(request.paneID) != nil else {
      return .failure(.notFound(kind: "pane", id: request.paneID.description))
    }
    guard activeCount < Self.totalLimit, active.values.count(where: { $0.caller == caller }) < Self.perCallerLimit
    else { return .failure(.overloaded) }
    let session = AgentTranscriptSession(
      paneID: request.paneID, limit: AgentTranscriptReader.clampedLimit(request.limit), service: self)
    active[ObjectIdentifier(session)] = (WeakSession(value: session), caller)
    logger.info("transcript stream opened for pane \(request.paneID.description, privacy: .public)")
    return .success(session)
  }

  func release(_ session: AgentTranscriptSession) {
    active.removeValue(forKey: ObjectIdentifier(session))
  }

  /// One page, for a client that pages back or does not stream.
  func read(_ request: IPC.AgentReadTranscriptRequest) async throws -> IPC.AgentTranscriptSnapshot {
    guard let context = dependencies.context(request.paneID) else {
      throw IPCError.notFound(kind: "pane", id: request.paneID.description)
    }
    if let before = request.before, before < 0 {
      throw IPCError.invalidParams(message: "before must not be negative", path: ["before"])
    }
    let home = dependencies.home
    let limit = AgentTranscriptReader.clampedLimit(request.limit)
    let expected = request.sessionID
    let before = request.before.map(UInt64.init)
    let snapshot = await Task.detached(priority: .userInitiated) { () -> IPC.AgentTranscriptSnapshot? in
      let resolution = AgentTranscriptReader.resolve(context, home: home)
      if let expected, resolution.sessionID != expected { return nil }
      return AgentTranscriptReader.snapshot(resolution, agent: context.agent, limit: limit, before: before).snapshot
    }.value
    guard let snapshot else {
      throw IPCError.conflict(reason: "the pane's agent is no longer in session \(expected ?? "")")
    }
    return snapshot
  }
}

/// One `agent.attachTranscript` stream. Pull-based: each frame is made
/// when the consumer asks for the next one, so a slow link holds one
/// frame at most and the record is read no faster than it is sent.
@MainActor
final class AgentTranscriptSession {
  let paneID: PaneID
  private let limit: Int
  private weak var service: AgentTranscriptService?
  private let dependencies: AgentTranscriptService.Dependencies

  private var seq = 0
  private var finished = false
  /// What the client was last told. Nil before the first frame.
  private var resolution: AgentTranscriptResolution?
  private var offset: UInt64 = 0
  private var pollsSinceResolve = 0
  private var quietPolls = 0

  init(paneID: PaneID, limit: Int, service: AgentTranscriptService) {
    self.paneID = paneID
    self.limit = limit
    self.service = service
    self.dependencies = service.dependencies
  }

  /// The next frame, or nil once the stream ends: the consumer went
  /// away, or the pane did.
  func next() async -> IPC.AgentTranscriptFrame? {
    while !finished, !Task.isCancelled {
      guard let context = dependencies.context(paneID) else { break }
      if let payload = await poll(context) {
        quietPolls = 0
        return makeFrame(payload)
      }
      quietPolls += 1
      if quietPolls >= dependencies.heartbeatEvery {
        quietPolls = 0
        return makeFrame(.heartbeat)
      }
      do {
        try await dependencies.clock.sleep(for: dependencies.pollInterval)
      } catch {
        break
      }
    }
    end()
    return nil
  }

  nonisolated func jsonFrames() -> AsyncStream<JSONValue> {
    AsyncStream(
      unfolding: { [self] in
        guard let frame = await self.next() else { return nil }
        do {
          return try JSONValue.encoded(frame)
        } catch {
          await self.end()
          return nil
        }
      },
      onCancel: { [self] in
        Task { @MainActor in self.end() }
      })
  }

  func end() {
    guard !finished else { return }
    finished = true
    service?.release(self)
  }

  // MARK: - Internals

  /// One look at the pane: a `reset` when its session changed, an
  /// `append` when its record grew, nil when nothing happened.
  private func poll(_ context: PaneAgentContext) async -> IPC.AgentTranscriptPayload? {
    let home = dependencies.home
    let limit = limit
    // A pane waiting for its record is looked up on every poll, so the
    // chat appears as soon as the record does.
    let eager: Bool
    switch resolution {
    case nil, .waiting: eager = true
    case .ready, .unavailable: eager = false
    }
    pollsSinceResolve += 1
    if eager || pollsSinceResolve >= dependencies.resolveEvery {
      pollsSinceResolve = 0
      let current = resolution
      let changed = await Task.detached(priority: .userInitiated) { () -> Change? in
        let resolved = AgentTranscriptReader.resolve(context, home: home)
        guard resolved != current else { return nil }
        return Change(
          resolution: resolved,
          snapshot: AgentTranscriptReader.snapshot(resolved, agent: context.agent, limit: limit))
      }.value
      if let changed {
        // A record that vanished mid-read comes back as `waiting`: keep
        // looking rather than remember it as read.
        if case .ready(let sessionID, _) = changed.resolution, changed.snapshot.endOffset == nil {
          resolution = .waiting(sessionID: sessionID)
        } else {
          resolution = changed.resolution
        }
        offset = changed.snapshot.endOffset ?? 0
        return .reset(changed.snapshot.snapshot)
      }
    }
    guard case .ready(_, let transcript) = resolution else { return nil }
    let from = offset
    let page = await Task.detached(priority: .userInitiated) {
      AgentTranscriptFile.readForward(at: transcript, from: from) { ClaudeTranscriptDecoder.items(fromLine: $0) }
    }.value
    guard let page else {
      // Replaced or removed: start over on the next poll.
      resolution = nil
      return nil
    }
    offset = page.endOffset
    return page.items.isEmpty ? nil : .append(page.items)
  }

  private nonisolated struct Change: Sendable {
    var resolution: AgentTranscriptResolution
    var snapshot: AgentTranscriptReader.Snapshot
  }

  private func makeFrame(_ payload: IPC.AgentTranscriptPayload) -> IPC.AgentTranscriptFrame {
    seq += 1
    return IPC.AgentTranscriptFrame(seq: seq, payload: payload)
  }
}
