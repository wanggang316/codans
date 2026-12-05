import CodansCore
import CodansIPC
import CodansRemote
import ComposableArchitecture
import Foundation
import Network
import os

/// What a successful connect learned from the Mac.
nonisolated struct RemoteSessionInfo: Equatable, Sendable {
  var serverVersion: String
  /// The permission the Mac reported at handshake. Nil from a Mac that
  /// predates the field; the UI then treats the device as read-only.
  var permission: IPC.RemotePermission?
  /// `system.hello`'s protocol minor. Minor 2 brings the live terminal
  /// (`pane.attachStream`, `terminal.sendEvents`) and tab/pane management;
  /// minor 4 terminal seats, which size the pane for this device.
  var protocolMinor: Int = 1
  /// How this session reached the Mac.
  var route: Route = .lan
  /// Where the Mac says it can be reached from outside the LAN; nil when
  /// it does not allow that (or predates the relay).
  var relay: RemoteRelayCoordinates?

  enum Route: Equatable, Sendable {
    case lan
    case relay
  }

  /// Whether the Mac serves the live terminal and typed key events.
  var supportsLiveTerminal: Bool { Self.supportsLiveTerminal(protocolMinor: protocolMinor) }

  static func supportsLiveTerminal(protocolMinor: Int) -> Bool { protocolMinor >= 2 }

  /// Whether the Mac gives this device a terminal seat of its own.
  var supportsSeats: Bool { protocolMinor >= 4 }

  /// Whether the Mac serves an agent's conversation as rows
  /// (`agent.attachTranscript`), for the chat view.
  var supportsTranscripts: Bool { protocolMinor >= 5 }

  /// Whether `relay` is the Mac's answer: from minor 3 a nil relay means
  /// outside access is off. An older Mac has no answer at all, and must not
  /// erase a relay the phone learned from another build.
  var reportsRelay: Bool { protocolMinor >= 3 }
}

/// An open session: handshake facts plus the `events.subscribe` stream,
/// whose first element is always a snapshot.
nonisolated struct RemoteSession: Sendable {
  var info: RemoteSessionInfo
  var events: AsyncThrowingStream<IPC.EventFrame, Error>
}

/// What `hierarchy.createWorktree` makes: a branch, and the New Worktree
/// form's choices for it. Each nil leaves the Mac's default.
nonisolated struct NewWorktreeSpec: Equatable, Sendable {
  var branch: String
  /// What a new branch starts from.
  var baseRef: String?
  var fetchOrigin: Bool?
  var copyIgnored: Bool?
  var copyUntracked: Bool?
}

/// The network seam of the app. Reducers talk to the Mac only through this
/// dependency, so connection, agents and pane-detail logic are testable
/// without a gateway. The live value keeps one session (a control and an
/// events connection) per process, shared by every scene.
nonisolated struct RemoteClient: Sendable {
  /// Browses for the gateway: the endpoints it may be at, best first.
  /// Throws `macNotFound` when none advertises, `localNetworkDenied` when
  /// iOS forbids browsing.
  var discover: @Sendable (_ gateway: PairedGateway) async throws -> [NWEndpoint]
  /// Handshakes with the first endpoint that answers, opens both
  /// connections and subscribes to events. Replaces any previous session.
  var connect:
    @Sendable (_ gateway: PairedGateway, _ endpoints: [NWEndpoint], _ credential: RemoteTLS.PSKCredential)
      async throws -> RemoteSession
  /// Like `connect`, but through the relay in `gateway.relay`: for when
  /// Bonjour finds nothing. Refusals the relay answers with are mapped to
  /// what they mean ("Mac offline", "not allowed") rather than surfacing as
  /// a failed TLS handshake.
  var connectRelay:
    @Sendable (_ gateway: PairedGateway, _ credential: RemoteTLS.PSKCredential) async throws -> RemoteSession
  /// Closes both connections. Idempotent.
  var disconnect: @Sendable () async -> Void
  /// Whether the Mac still answers on the control connection: one
  /// `system.ping` with a short timeout. False without a session.
  var isReachable: @Sendable () async -> Bool
  /// Whether the Mac answers on the local network right now: Bonjour finds
  /// it and one TLS-PSK handshake completes, on a connection closed again
  /// at once. The current session is left alone. Asked while a session
  /// runs through the relay, to learn when the LAN is worth returning to.
  var isReachableOnLAN:
    @Sendable (_ gateway: PairedGateway, _ credential: RemoteTLS.PSKCredential) async -> Bool
  /// `pane.read` with `tail` lines of plain text.
  var readPane: @Sendable (_ paneID: String, _ tail: Int) async throws -> String
  var sendInput: @Sendable (_ paneID: String, _ text: String) async throws -> Void
  var sendKey: @Sendable (_ paneID: String, _ key: IPC.TerminalNamedKey) async throws -> Void
  /// `agent.listProfiles`: every profile the Mac knows, enabled or not.
  var listProfiles: @Sendable () async throws -> [IPC.AgentProfileSummary]
  /// `hierarchy.createWorktree` for a branch (the Mac picks the path);
  /// returns the new worktree's ID.
  var createWorktree: @Sendable (_ projectID: String, _ spec: NewWorktreeSpec) async throws -> String
  /// `hierarchy.worktreeOptions`: the branches and defaults of a project's
  /// New Worktree form. A Mac from before the method answers with an error.
  var worktreeOptions: @Sendable (_ projectID: String) async throws -> IPC.WorktreeOptions
  /// `agent.listSkills`: the Agent Skills an agent can call where it would
  /// start, for the prompt's completion.
  var listSkills: @Sendable (_ query: SkillQuery) async throws -> IPC.AgentSkillsResponse
  /// `hierarchy.listFiles`: one directory of a project's working tree. A
  /// nil worktree is the project's main checkout; `path` is relative to
  /// the tree's root.
  var listFiles:
    @Sendable (_ projectID: String, _ worktreeID: String?, _ path: String) async throws -> IPC.FileListResponse
  /// `agent.launch` in the background with `prompt` as the agent's first
  /// message; returns the new pane's ID when the Mac created one.
  var launchAgent:
    @Sendable (_ projectID: String, _ worktreeID: String, _ profile: String, _ prompt: String?) async throws -> String?
  /// `pane.attachStream` on a connection of its own, closed when the
  /// stream ends or its consumer stops iterating. With a `seat` grid the
  /// Mac also opens a terminal seat for this device (protocol minor 4),
  /// taking the lead as `claim` says.
  var attachStream:
    @Sendable (_ paneID: String, _ seat: IPC.TerminalGridSize?, _ claim: IPC.TerminalSizeClaim?) async throws ->
      AsyncThrowingStream<IPC.TerminalStreamFrame, Error>
  /// `agent.attachTranscript` on a connection of its own: the conversation
  /// of the agent in a pane, as rows. The first frame is a `reset`.
  var attachTranscript:
    @Sendable (_ paneID: String) async throws -> AsyncThrowingStream<IPC.AgentTranscriptFrame, Error>
  /// `agent.readTranscript`: the page of `sessionID`'s conversation before
  /// `before`, an earlier page's `olderCursor`.
  var readTranscript:
    @Sendable (_ paneID: String, _ sessionID: String?, _ before: Int) async throws -> IPC.AgentTranscriptSnapshot
  /// `pane.setStreamSize`: this device's seat grid changed.
  var setSeatSize: @Sendable (_ paneID: String, _ size: IPC.TerminalGridSize) async throws -> Void
  /// `pane.claimSize`: take the pane's size now (true) or give it back (false).
  var claimSize: @Sendable (_ paneID: String, _ claim: Bool) async throws -> Void
  /// `pane.input`: bytes typed through the seat.
  var typeBytes: @Sendable (_ paneID: String, _ bytes: Data) async throws -> Void
  /// `terminal.sendEvents`: one ordered batch.
  var sendEvents:
    @Sendable (_ paneID: String, _ events: [IPC.TerminalInputEvent]) async throws -> IPC.TerminalSendEventsResult
  /// `hierarchy.createTab` in `location`'s worktree, then
  /// `hierarchy.openPane` in it: the Mac creates tabs empty. The pane starts
  /// in `workingDirectory`, or the worktree's root when nil. Returns the new
  /// pane's ID.
  var createTab: @Sendable (_ location: PaneLocator, _ workingDirectory: String?) async throws -> String
  /// `hierarchy.splitPane` beside `location.paneID`; returns the new pane's ID.
  var splitPane: @Sendable (_ location: PaneLocator, _ direction: SplitDirection) async throws -> String
  /// `hierarchy.renameTab`; an empty name clears the user's name.
  var renameTab: @Sendable (_ location: PaneLocator, _ name: String) async throws -> Void
  /// `hierarchy.closeTab`: ends every pane's process in the tab.
  var closeTab: @Sendable (_ location: PaneLocator) async throws -> Void
  /// `hierarchy.closePane`: ends the pane's process.
  var closePane: @Sendable (_ location: PaneLocator) async throws -> Void
  /// `hierarchy.activateTab`: shows the tab on the Mac, which opens its
  /// panes' terminals there.
  var activateTab: @Sendable (_ tabID: String) async throws -> Void
  /// `hierarchy.renameWorktree`: the worktree's label in the list; its
  /// path and branch stay.
  var renameWorktree: @Sendable (_ projectID: String, _ worktreeID: String, _ name: String) async throws -> Void
  /// `hierarchy.setWorktreePinned`: the Mac sidebar's Pin and Unpin.
  var setWorktreePinned: @Sendable (_ projectID: String, _ worktreeID: String, _ pinned: Bool) async throws -> Void
  /// `hierarchy.archiveWorktree`: the Mac sidebar's Archive. It returns
  /// when the Mac has hidden the worktree.
  var archiveWorktree: @Sendable (_ projectID: String, _ worktreeID: String) async throws -> Void
}

/// Where a pane sits, as the hierarchy methods address it.
nonisolated struct PaneLocator: Equatable, Sendable {
  var projectID: String
  var worktreeID: String
  var tabID: String
  var paneID: String
}

/// A split direction as `hierarchy.splitPane` names it.
nonisolated enum SplitDirection: String, Equatable, Sendable {
  case right
  case down
}

nonisolated extension RemoteClient: DependencyKey {
  static let liveValue: RemoteClient = {
    let sessions = LiveRemoteSessions()
    return RemoteClient(
      // With a relay to fall back on, Bonjour gets a short look first.
      discover: { gateway in
        if DemoMode.forcesRelay, gateway.relay != nil { throw RemoteFailure.macNotFound(gateway.displayName) }
        // On cellular alone there is no local network to browse: go
        // straight to the relay instead of waiting out the Bonjour look.
        if gateway.relay != nil, await !LocalNetworkPath.isAvailable() {
          throw RemoteFailure.macNotFound(gateway.displayName)
        }
        return try await GatewayDiscovery.resolve(
          gateway, timeout: gateway.relay == nil ? .seconds(8) : GatewayDiscovery.relayBackedTimeout)
      },
      connect: { try await sessions.connect($0, endpoints: $1, credential: $2) },
      connectRelay: { try await sessions.connectRelay($0, credential: $1) },
      disconnect: { await sessions.disconnect() },
      isReachable: { await sessions.isReachable() },
      isReachableOnLAN: { gateway, credential in
        guard !DemoMode.forcesRelay,
          let endpoints = try? await GatewayDiscovery.resolve(gateway, timeout: .milliseconds(1500))
        else { return false }
        return await LiveRemoteSessions.answersHandshake(endpoints, credential: credential)
      },
      readPane: { paneID, tail in try await retryingOnce { try await sessions.readPane(paneID, tail: tail) } },
      sendInput: { try await sessions.sendInput($0, text: $1) },
      sendKey: { try await sessions.sendKey($0, key: $1) },
      listProfiles: { try await retryingOnce { try await sessions.listProfiles() } },
      createWorktree: { try await sessions.createWorktree(projectID: $0, spec: $1) },
      worktreeOptions: { projectID in try await retryingOnce { try await sessions.worktreeOptions(projectID: projectID) } },
      listSkills: { query in try await retryingOnce { try await sessions.listSkills(query) } },
      listFiles: { projectID, worktreeID, path in
        try await retryingOnce {
          try await sessions.listFiles(projectID: projectID, worktreeID: worktreeID, path: path)
        }
      },
      launchAgent: { try await sessions.launchAgent(projectID: $0, worktreeID: $1, profile: $2, prompt: $3) },
      attachStream: { try await sessions.attachStream($0, seat: $1, claim: $2) },
      attachTranscript: { try await sessions.attachTranscript($0) },
      readTranscript: { paneID, sessionID, before in
        try await retryingOnce {
          try await sessions.readTranscript(paneID, sessionID: sessionID, before: before)
        }
      },
      setSeatSize: { try await sessions.setSeatSize($0, size: $1) },
      claimSize: { try await sessions.claimSize($0, claim: $1) },
      typeBytes: { try await sessions.typeBytes($0, bytes: $1) },
      sendEvents: { try await sessions.sendEvents($0, events: $1) },
      createTab: { try await sessions.createTab($0, workingDirectory: $1) },
      splitPane: { try await sessions.splitPane($0, direction: $1) },
      renameTab: { try await sessions.renameTab($0, name: $1) },
      closeTab: { try await sessions.closeTab($0) },
      closePane: { try await sessions.closePane($0) },
      activateTab: { try await sessions.activateTab($0) },
      renameWorktree: { try await sessions.renameWorktree(projectID: $0, worktreeID: $1, name: $2) },
      setWorktreePinned: { try await sessions.setWorktreePinned(projectID: $0, worktreeID: $1, pinned: $2) },
      archiveWorktree: { try await sessions.archiveWorktree(projectID: $0, worktreeID: $1) }
    )
  }()

  static let testValue = RemoteClient(
    discover: unimplemented("RemoteClient.discover"),
    connect: unimplemented("RemoteClient.connect"),
    connectRelay: unimplemented("RemoteClient.connectRelay"),
    disconnect: unimplemented("RemoteClient.disconnect"),
    isReachable: unimplemented("RemoteClient.isReachable", placeholder: false),
    isReachableOnLAN: unimplemented("RemoteClient.isReachableOnLAN", placeholder: false),
    readPane: unimplemented("RemoteClient.readPane"),
    sendInput: unimplemented("RemoteClient.sendInput"),
    sendKey: unimplemented("RemoteClient.sendKey"),
    listProfiles: unimplemented("RemoteClient.listProfiles"),
    createWorktree: unimplemented("RemoteClient.createWorktree"),
    worktreeOptions: unimplemented("RemoteClient.worktreeOptions"),
    listSkills: unimplemented("RemoteClient.listSkills"),
    listFiles: unimplemented("RemoteClient.listFiles"),
    launchAgent: unimplemented("RemoteClient.launchAgent"),
    attachStream: unimplemented("RemoteClient.attachStream"),
    attachTranscript: unimplemented("RemoteClient.attachTranscript"),
    readTranscript: unimplemented("RemoteClient.readTranscript"),
    setSeatSize: unimplemented("RemoteClient.setSeatSize"),
    claimSize: unimplemented("RemoteClient.claimSize"),
    typeBytes: unimplemented("RemoteClient.typeBytes"),
    sendEvents: unimplemented("RemoteClient.sendEvents"),
    createTab: unimplemented("RemoteClient.createTab"),
    splitPane: unimplemented("RemoteClient.splitPane"),
    renameTab: unimplemented("RemoteClient.renameTab"),
    closeTab: unimplemented("RemoteClient.closeTab"),
    closePane: unimplemented("RemoteClient.closePane"),
    activateTab: unimplemented("RemoteClient.activateTab"),
    renameWorktree: unimplemented("RemoteClient.renameWorktree"),
    setWorktreePinned: unimplemented("RemoteClient.setWorktreePinned"),
    archiveWorktree: unimplemented("RemoteClient.archiveWorktree")
  )
}

nonisolated extension RemoteClient {
  /// Runs an idempotent read, and once more if it timed out. A timed-out
  /// call whose connection still answers a ping keeps the session (see
  /// `withControl`), so the second try usually lands; a dead connection
  /// fails it fast. Writes are never retried: a repeated `sendInput` would
  /// type twice.
  static func retryingOnce<T: Sendable>(_ read: @Sendable () async throws -> T) async throws -> T {
    do {
      return try await read()
    } catch RemoteRPCClient.ClientError.timeout {
      return try await read()
    }
  }
}

nonisolated extension DependencyValues {
  var remoteClient: RemoteClient {
    get { self[RemoteClient.self] }
    set { self[RemoteClient.self] = newValue }
  }
}

/// Owner of the live control + events connections.
private actor LiveRemoteSessions {
  /// Unary calls. Kept apart from the events stream because the Mac serves
  /// one connection's frames serially.
  private var control: RemoteRPCClient?
  private var events: RemoteRPCClient?
  /// Where and how the current session connected, so each terminal stream
  /// can open its own connection to the same gateway. Used when the Mac
  /// has no mux.
  private var streamTarget: (endpoint: NWEndpoint, credential: RemoteTLS.PSKCredential)?
  /// The session's one connection when the Mac multiplexes (D73): control,
  /// events and every terminal stream are channels on it.
  private var mux: RemoteMuxConnection?
  /// One client per live terminal stream, on a channel or a connection of
  /// its own: the Mac serves each one's frames serially, so a busy pane
  /// would otherwise hold up every other call.
  private var streams: [UUID: RemoteRPCClient] = [:]
  /// Bumped by every `disconnect`, so a stream connection that finishes
  /// opening after its session was replaced is closed, not kept.
  private var sessionGeneration = 0
  /// The loopback bridge while the session runs through the relay; every
  /// connection of the session (control, events, streams) dials it.
  private var relayBridge: RelayLoopbackBridge?

  func connect(
    _ gateway: PairedGateway, endpoints candidates: [NWEndpoint], credential: RemoteTLS.PSKCredential
  ) async throws -> RemoteSession {
    await disconnect()
    return try await open(gateway, endpoints: candidates, credential: credential, route: .lan)
  }

  func connectRelay(_ gateway: PairedGateway, credential: RemoteTLS.PSKCredential) async throws -> RemoteSession {
    await disconnect()
    guard let relay = gateway.relay else { throw RemoteFailure.macNotFound(gateway.displayName) }
    let bridge = RelayLoopbackBridge(relay: relay, token: RemoteRelay.phoneToken(psk: credential.key))
    do {
      let endpoint = try await bridge.start()
      relayBridge = bridge
      return try await open(gateway, endpoints: [endpoint], credential: credential, route: .relay)
    } catch {
      let refusal = bridge.lastRefusal
      bridge.stop()
      if relayBridge === bridge { relayBridge = nil }
      try Task.checkCancellation()
      if let failure = RemoteFailure.relayRefusal(refusal, gateway: gateway) { throw failure }
      // The relay carried the session and it still broke before the Mac's
      // TLS answer. Through the loopback bridge that is a dropped socket,
      // never the Mac saying no to this device.
      if case RemoteHandshake.HandshakeError.transport = error {
        throw RemoteFailure(.other, "The relay connection to \(gateway.displayName) was interrupted.")
      }
      throw error
    }
  }

  private func open(
    _ gateway: PairedGateway, endpoints candidates: [NWEndpoint], credential: RemoteTLS.PSKCredential,
    route: RemoteSessionInfo.Route
  ) async throws -> RemoteSession {
    let hello = HelloRequest(clientVersion: Self.clientVersion, clientBinary: "codans-mobile")
    let budget = Self.handshakeBudget(candidates: candidates.count, route: route, hasRelay: gateway.relay != nil)
    let started = ContinuousClock.now
    // A Mac known to multiplex is dialled on the mux straight away; one
    // seen for the first time (or last seen without a mux) gets a plain
    // connection whose hello says whether it has one.
    let muxFirst = !DemoMode.disablesMux && MuxMemory.contains(gateway.deviceID)
    let gatewayID = gateway.deviceID
    let opened = try await CandidateRace.first(
      of: candidates,
      empty: RemoteFailure.macNotFound(gateway.displayName),
      attempt: { candidate -> Opened in
        if muxFirst {
          do {
            let connection = try await RemoteMuxConnection.connect(
              to: candidate, credential: credential, timeout: budget)
            if let clients = await Self.openChannels(on: connection, hello: hello, timeout: budget) {
              return .multiplexed(connection, control: clients.control, events: clients.events, candidate)
            }
            MuxMemory.forget(gatewayID)
          } catch RemoteHandshake.HandshakeError.muxNotAccepted {
            // The Mac went back to a build without a mux.
            MuxMemory.forget(gatewayID)
          }
        }
        let control = try await RemoteRPCClient.connect(
          to: candidate, credential: credential, hello: hello, timeout: budget)
        return .plain(control, candidate)
      },
      discard: { await $0.close() },
      // A refusal is an answer from a live gateway; a stale candidate
      // racing it only times out, which must not hide it.
      prefers: { error in
        if case RemoteHandshake.HandshakeError.refused = error { return true }
        return false
      }
    )
    let session: RemoteRPCClient
    let events: RemoteRPCClient
    let endpoint: NWEndpoint
    switch opened {
    case .multiplexed(let connection, let control, let eventsClient, let candidate):
      session = control
      events = eventsClient
      endpoint = candidate
      self.mux = connection
    case .plain(let first, let candidate):
      endpoint = candidate
      if await first.serverHello?.remoteMux == RemoteMux.version {
        MuxMemory.remember(gatewayID)
      } else {
        MuxMemory.forget(gatewayID)
      }
      if await first.serverHello?.remoteMux == RemoteMux.version,
        let multiplexed = await Self.openMultiplexed(
          endpoint, credential: credential, hello: hello, timeout: budget)
      {
        // Everything moves onto the one multiplexed connection; the first
        // connection only served to learn that the Mac has a mux.
        await first.close()
        session = multiplexed.control
        events = multiplexed.events
        self.mux = multiplexed.connection
      } else {
        session = first
        do {
          events = try await RemoteRPCClient.connect(to: endpoint, credential: credential, hello: hello)
        } catch {
          await first.close()
          throw error
        }
      }
    }
    // The hello is the Mac's answer and stays valid for the session
    // whichever connections carry it afterwards.
    let serverHello = await session.serverHello
    let elapsed = (ContinuousClock.now - started).components
    let millis = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    let muxUse = self.mux == nil ? "none" : (muxFirst ? "direct" : "after hello")
    TerminalScrollProbe.shared.setRoute((route == .relay ? "relay" : "lan") + (self.mux == nil ? "" : "+mux"))
    Self.logger.info(
      "session opened in \(millis) ms (\(candidates.count) candidates, mux \(muxUse, privacy: .public))"
    )
    self.control = session
    self.events = events
    self.streamTarget = (endpoint, credential)

    let stream = try await events.subscribe(
      .eventsSubscribe, params: IPC.EventsSubscribeRequest(), as: IPC.EventFrame.self)
    return RemoteSession(
      info: RemoteSessionInfo(
        serverVersion: serverHello?.serverVersion ?? "",
        permission: serverHello?.remotePermission,
        protocolMinor: serverHello?.protocolMinor ?? 1,
        route: route,
        relay: serverHello?.relay
      ),
      events: stream
    )
  }

  /// Opens the session's multiplexed connection with its control and
  /// events channels. Nil when any step fails: the caller then carries on
  /// with a connection per client, as with a Mac that has no mux, so the
  /// mux can never be the reason a session does not open.
  private static func openMultiplexed(
    _ endpoint: NWEndpoint, credential: RemoteTLS.PSKCredential, hello: HelloRequest, timeout: Duration
  ) async -> (connection: RemoteMuxConnection, control: RemoteRPCClient, events: RemoteRPCClient)? {
    guard !DemoMode.disablesMux,
      let connection = try? await RemoteMuxConnection.connect(to: endpoint, credential: credential, timeout: timeout)
    else { return nil }
    guard let clients = await openChannels(on: connection, hello: hello, timeout: timeout) else { return nil }
    return (connection, clients.control, clients.events)
  }

  /// Opens the control and events channels side by side. Closes the
  /// connection and answers nil when either fails.
  private static func openChannels(
    on connection: RemoteMuxConnection, hello: HelloRequest, timeout: Duration
  ) async -> (control: RemoteRPCClient, events: RemoteRPCClient)? {
    async let control = connection.openClient(hello: hello, timeout: timeout)
    async let events = connection.openClient(hello: hello, timeout: timeout)
    do {
      return (try await control, try await events)
    } catch {
      await connection.close()
      return nil
    }
  }

  /// What one candidate's attempt produced.
  private enum Opened: Sendable {
    case multiplexed(RemoteMuxConnection, control: RemoteRPCClient, events: RemoteRPCClient, NWEndpoint)
    case plain(RemoteRPCClient, NWEndpoint)

    func close() async {
      switch self {
      case .multiplexed(let connection, _, _, _): await connection.close()
      case .plain(let client, _): await client.close()
      }
    }
  }

  private static let logger = Logger(subsystem: "com.gumpw.codans.mobile", category: "remote-session")

  /// How long one candidate's handshake may take.
  ///
  /// - Through the relay: a little longer than the relay waits for the Mac
  ///   (`RemoteRelay.sessionTimeout`), so its answer ("the Mac did not take
  ///   the session") arrives before this side gives up and can be shown.
  /// - On the LAN with a relay to fall back on: short. A LAN handshake
  ///   takes well under a second, and a candidate that does not answer (a
  ///   stale advertisement, a guest network that isolates its clients, a
  ///   sleep proxy answering for a sleeping Mac) must leave the relay its
  ///   share of the attempt.
  /// - Several LAN candidates: a stale advertisement never answers, so each
  ///   gets a shorter budget before moving on to the next.
  static func handshakeBudget(candidates: Int, route: RemoteSessionInfo.Route, hasRelay: Bool) -> Duration {
    if route == .relay { return .seconds(RemoteRelay.sessionTimeout + 1) }
    if hasRelay { return .seconds(candidates > 1 ? 2 : 4) }
    return candidates > 1 ? .seconds(5) : RemoteHandshake.defaultTimeout
  }

  func isReachable() async -> Bool {
    guard let control else { return false }
    return await Self.answersPing(control)
  }

  /// Whether any of `candidates` completes a handshake within a couple of
  /// seconds. A Bonjour record alone does not count: a sleep proxy or a
  /// stale record advertises a Mac that would never answer, and leaving a
  /// working relay session for it would only come straight back.
  static func answersHandshake(_ candidates: [NWEndpoint], credential: RemoteTLS.PSKCredential) async -> Bool {
    let hello = HelloRequest(clientVersion: clientVersion, clientBinary: "codans-mobile")
    for candidate in candidates.prefix(2) {
      guard
        let probe = try? await RemoteRPCClient.connect(
          to: candidate, credential: credential, hello: hello, timeout: .seconds(2))
      else { continue }
      await probe.close()
      return true
    }
    return false
  }

  func disconnect() async {
    let control = self.control
    let events = self.events
    let streams = self.streams.values
    self.control = nil
    self.events = nil
    self.streamTarget = nil
    self.streams = [:]
    let mux = self.mux
    self.mux = nil
    let bridge = relayBridge
    relayBridge = nil
    sessionGeneration += 1
    await control?.close()
    await events?.close()
    for stream in streams { await stream.close() }
    await mux?.close()
    bridge?.stop()
  }

  func attachStream(
    _ paneID: String, seat: IPC.TerminalGridSize?, claim: IPC.TerminalSizeClaim?
  ) async throws -> AsyncThrowingStream<IPC.TerminalStreamFrame, Error> {
    // The Mac's own 16 ms, one frame of a 60 Hz display. At 33 ms a
    // full-screen program scrolled by a swipe redrew at 30 Hz at best,
    // each redraw up to two frames late, which read as stutter.
    let request = IPC.PaneAttachStreamRequest(
      paneID: try Self.paneID(paneID), coalesceMillis: 16, seat: seat, claim: claim)
    return try await openStream(.paneAttachStream, params: request, as: IPC.TerminalStreamFrame.self)
  }

  func attachTranscript(_ paneID: String) async throws -> AsyncThrowingStream<IPC.AgentTranscriptFrame, Error> {
    let request = IPC.AgentAttachTranscriptRequest(paneID: try Self.paneID(paneID))
    return try await openStream(.agentAttachTranscript, params: request, as: IPC.AgentTranscriptFrame.self)
  }

  func readTranscript(_ paneID: String, sessionID: String?, before: Int) async throws -> IPC.AgentTranscriptSnapshot {
    let request = IPC.AgentReadTranscriptRequest(
      paneID: try Self.paneID(paneID), sessionID: sessionID, before: before)
    return try await withControl { control in
      try await control.call(.agentReadTranscript, params: request, as: IPC.AgentTranscriptSnapshot.self)
    }
  }

  /// A streaming call on a connection of its own, closed when the stream
  /// ends or its consumer stops iterating.
  private func openStream<Params: Encodable & Sendable, Frame: Decodable & Sendable>(
    _ method: IPC.Method, params request: Params, as frameType: Frame.Type
  ) async throws -> AsyncThrowingStream<Frame, Error> {
    guard let target = streamTarget else { throw RemoteRPCClient.ClientError.connectionClosed }
    let generation = sessionGeneration
    let hello = HelloRequest(clientVersion: Self.clientVersion, clientBinary: "codans-mobile")
    let client: RemoteRPCClient
    if let mux {
      // A channel on the session's connection: no new handshake, and
      // through the relay no new session.
      client = try await mux.openClient(hello: hello)
    } else {
      client = try await RemoteRPCClient.connect(to: target.endpoint, credential: target.credential, hello: hello)
    }
    // The session may have been torn down, or replaced by one to another
    // Mac, while this connection opened.
    guard sessionGeneration == generation else {
      await client.close()
      throw RemoteRPCClient.ClientError.connectionClosed
    }
    let id = UUID()
    streams[id] = client
    let frames: AsyncThrowingStream<Frame, Error>
    do {
      frames = try await client.subscribe(method, params: request, as: frameType)
    } catch {
      await closeStream(id)
      throw error
    }
    // Relay so the connection closes with the stream, whichever side ends it.
    let (relay, continuation) = AsyncThrowingStream<Frame, Error>.makeStream()
    let pump = Task {
      do {
        for try await frame in frames { continuation.yield(frame) }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
      await self.closeStream(id)
    }
    continuation.onTermination = { _ in
      pump.cancel()
      Task { await self.closeStream(id) }
    }
    return relay
  }

  private func closeStream(_ id: UUID) async {
    guard let client = streams.removeValue(forKey: id) else { return }
    await client.close()
  }

  func setSeatSize(_ paneID: String, size: IPC.TerminalGridSize) async throws {
    let params = IPC.PaneSetStreamSizeRequest(paneID: try Self.paneID(paneID), size: size)
    _ = try await withControl { try await $0.callRaw(.paneSetStreamSize, params: params) }
  }

  func claimSize(_ paneID: String, claim: Bool) async throws {
    let params = IPC.PaneClaimSizeRequest(paneID: try Self.paneID(paneID), claim: claim)
    _ = try await withControl { try await $0.callRaw(.paneClaimSize, params: params) }
  }

  func typeBytes(_ paneID: String, bytes: Data) async throws {
    let params = IPC.PaneInputRequest(paneID: try Self.paneID(paneID), bytes: bytes)
    _ = try await withControl { try await $0.callRaw(.paneInput, params: params) }
  }

  func sendEvents(_ paneID: String, events: [IPC.TerminalInputEvent]) async throws -> IPC.TerminalSendEventsResult {
    let request = IPC.TerminalSendEventsRequest(paneID: try Self.paneID(paneID), events: events)
    return try await withControl { control in
      try await control.call(.terminalSendEvents, params: request, as: IPC.TerminalSendEventsResult.self)
    }
  }

  func createTab(_ location: PaneLocator, workingDirectory: String?) async throws -> String {
    let projectID = ProjectID(raw: try Self.uuid(location.projectID))
    let worktreeID = WorktreeID(raw: try Self.uuid(location.worktreeID))
    let params = CreateTabParams(projectID: projectID, worktreeID: worktreeID)
    let tabID = try await withControl { control in
      try await control.call(.hierarchyCreateTab, params: params, as: IDResult<TabID>.self)
    }.id
    // An empty directory asks the Mac for the worktree's root, which the
    // phone's hierarchy does not carry.
    let pane = OpenPaneParams(
      projectID: projectID, worktreeID: worktreeID, tabID: tabID,
      workingDirectory: workingDirectory ?? "", initialCommand: nil, labels: [])
    return try await withControl { control in
      try await control.call(.hierarchyOpenPane, params: pane, as: IDResult<PaneID>.self)
    }.id.description
  }

  func splitPane(_ location: PaneLocator, direction: SplitDirection) async throws -> String {
    let params = SplitPaneParams(
      paneID: try Self.paneID(location.paneID), tabID: TabID(raw: try Self.uuid(location.tabID)),
      worktreeID: WorktreeID(raw: try Self.uuid(location.worktreeID)),
      projectID: ProjectID(raw: try Self.uuid(location.projectID)),
      direction: direction.rawValue)
    return try await withControl { control in
      try await control.call(.hierarchySplitPane, params: params, as: IDResult<PaneID>.self)
    }.id.description
  }

  func renameTab(_ location: PaneLocator, name: String) async throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let params = RenameTabParams(
      id: TabID(raw: try Self.uuid(location.tabID)), worktreeID: WorktreeID(raw: try Self.uuid(location.worktreeID)),
      projectID: ProjectID(raw: try Self.uuid(location.projectID)), name: trimmed.isEmpty ? nil : trimmed)
    _ = try await withControl { try await $0.callRaw(.hierarchyRenameTab, params: params) }
  }

  func renameWorktree(projectID: String, worktreeID: String, name: String) async throws {
    let params = RenameWorktreeParams(
      id: WorktreeID(raw: try Self.uuid(worktreeID)), projectID: ProjectID(raw: try Self.uuid(projectID)),
      name: name.trimmingCharacters(in: .whitespacesAndNewlines))
    _ = try await withControl { try await $0.callRaw(.hierarchyRenameWorktree, params: params) }
  }

  func setWorktreePinned(projectID: String, worktreeID: String, pinned: Bool) async throws {
    let params = SetWorktreePinnedParams(
      id: WorktreeID(raw: try Self.uuid(worktreeID)), projectID: ProjectID(raw: try Self.uuid(projectID)),
      pinned: pinned)
    _ = try await withControl { try await $0.callRaw(.hierarchySetWorktreePinned, params: params) }
  }

  /// How long the Mac may take to archive. The project's archive script
  /// runs first, so the answer can come much later than other calls.
  static let archiveTimeout: Duration = .seconds(180)

  func archiveWorktree(projectID: String, worktreeID: String) async throws {
    let params = ArchiveWorktreeParams(
      id: WorktreeID(raw: try Self.uuid(worktreeID)), projectID: ProjectID(raw: try Self.uuid(projectID)))
    _ = try await withControl {
      try await $0.callRaw(.hierarchyArchiveWorktree, params: params, timeout: Self.archiveTimeout)
    }
  }

  func closeTab(_ location: PaneLocator) async throws {
    let params = TabLocatorParams(
      id: TabID(raw: try Self.uuid(location.tabID)), worktreeID: WorktreeID(raw: try Self.uuid(location.worktreeID)),
      projectID: ProjectID(raw: try Self.uuid(location.projectID)))
    _ = try await withControl { try await $0.callRaw(.hierarchyCloseTab, params: params) }
  }

  func closePane(_ location: PaneLocator) async throws {
    let params = PaneLocatorParams(
      id: try Self.paneID(location.paneID), tabID: TabID(raw: try Self.uuid(location.tabID)),
      worktreeID: WorktreeID(raw: try Self.uuid(location.worktreeID)),
      projectID: ProjectID(raw: try Self.uuid(location.projectID)))
    _ = try await withControl { try await $0.callRaw(.hierarchyClosePane, params: params) }
  }

  func activateTab(_ tabID: String) async throws {
    let params = IDParams(id: try Self.uuid(tabID))
    _ = try await withControl { try await $0.callRaw(.hierarchyActivateTab, params: params) }
  }

  func readPane(_ paneID: String, tail: Int) async throws -> String {
    let request = IPC.PaneReadRequest(paneID: try Self.paneID(paneID), range: .all, tail: tail, raw: false)
    return try await withControl { control in
      try await control.call(.paneRead, params: request, as: IPC.PaneReadResponse.self).content
    }
  }

  func sendInput(_ paneID: String, text: String) async throws {
    let params = SendInputParams(paneID: try Self.paneID(paneID), text: text)
    _ = try await withControl { try await $0.callRaw(.terminalSendInput, params: params) }
  }

  func sendKey(_ paneID: String, key: IPC.TerminalNamedKey) async throws {
    let params = SendKeyParams(paneID: try Self.paneID(paneID), key: key)
    _ = try await withControl { try await $0.callRaw(.terminalSendKey, params: params) }
  }

  func listProfiles() async throws -> [IPC.AgentProfileSummary] {
    try await withControl { control in
      try await control.call(
        .agentListProfiles, params: [String: String](), as: IPC.AgentProfileListResponse.self
      ).profiles
    }
  }

  func createWorktree(projectID: String, spec: NewWorktreeSpec) async throws -> String {
    let params = CreateWorktreeParams(
      projectID: ProjectID(raw: try Self.uuid(projectID)), name: spec.branch, branch: spec.branch,
      baseRef: spec.baseRef, fetchOrigin: spec.fetchOrigin, copyIgnored: spec.copyIgnored,
      copyUntracked: spec.copyUntracked)
    return try await withControl { control in
      try await control.call(.hierarchyCreateWorktree, params: params, as: CreateWorktreeResult.self)
    }.id.raw.uuidString
  }

  func worktreeOptions(projectID: String) async throws -> IPC.WorktreeOptions {
    let request = IPC.DescribeRequest(id: try Self.uuid(projectID))
    return try await withControl { control in
      try await control.call(.hierarchyWorktreeOptions, params: request, as: IPC.WorktreeOptions.self)
    }
  }

  func listFiles(projectID: String, worktreeID: String?, path: String) async throws -> IPC.FileListResponse {
    let request = IPC.FileListRequest(
      projectID: ProjectID(raw: try Self.uuid(projectID)),
      worktreeID: try worktreeID.map { WorktreeID(raw: try Self.uuid($0)) }, path: path)
    return try await withControl { control in
      try await control.call(.hierarchyListFiles, params: request, as: IPC.FileListResponse.self)
    }
  }

  func listSkills(_ query: SkillQuery) async throws -> IPC.AgentSkillsResponse {
    let request = IPC.AgentSkillsRequest(
      projectID: ProjectID(raw: try Self.uuid(query.projectID)), profile: query.profileID.uuidString,
      worktreeID: try query.worktreeID.map { WorktreeID(raw: try Self.uuid($0)) }, sourceRef: query.sourceRef,
      copyIgnored: query.copyIgnored, copyUntracked: query.copyUntracked)
    return try await withControl { control in
      try await control.call(.agentListSkills, params: request, as: IPC.AgentSkillsResponse.self)
    }
  }

  func launchAgent(projectID: String, worktreeID: String, profile: String, prompt: String?) async throws -> String? {
    // `focus: false`: a launch from the phone must not pull the Mac's
    // window to the new tab under someone working there.
    let request = IPC.AgentLaunchRequest(
      projectID: ProjectID(raw: try Self.uuid(projectID)),
      worktreeID: WorktreeID(raw: try Self.uuid(worktreeID)),
      profile: profile,
      prompt: prompt,
      focus: false
    )
    return try await withControl { control in
      try await control.call(.agentLaunch, params: request, as: IPC.AgentLaunchResponse.self)
    }.paneID?.raw.uuidString
  }

  // MARK: - Internals

  /// `hierarchy.createWorktree` params and result, the part a phone may
  /// send: the Mac refuses `path` and `reuseExisting` from paired devices.
  private struct CreateWorktreeParams: Encodable, Sendable {
    let projectID: ProjectID
    let name: String
    let branch: String
    /// Each nil leaves the Mac's default.
    let baseRef: String?
    let fetchOrigin: Bool?
    let copyIgnored: Bool?
    let copyUntracked: Bool?
  }

  private struct CreateWorktreeResult: Decodable, Sendable {
    let id: WorktreeID
  }

  /// Tab and pane management params, as the Mac's hierarchy handlers
  /// declare them. Like the terminal params below they live next to the
  /// handlers, not in CodansIPC; the shapes are the stable wire contract
  /// the CLI also relies on. Every ID is one of the Mac's `HierarchyID`
  /// types, which encode as `{"raw": "<uuid>"}`, not as a bare string; a
  /// bare UUID fails to decode on the Mac.
  private struct CreateTabParams: Encodable, Sendable {
    let projectID: ProjectID
    let worktreeID: WorktreeID
  }

  private struct OpenPaneParams: Encodable, Sendable {
    let projectID: ProjectID
    let worktreeID: WorktreeID
    let tabID: TabID
    let workingDirectory: String
    let initialCommand: String?
    let labels: [String]
  }

  private struct SplitPaneParams: Encodable, Sendable {
    let paneID: PaneID
    let tabID: TabID
    let worktreeID: WorktreeID
    let projectID: ProjectID
    let direction: String
  }

  private struct RenameTabParams: Encodable, Sendable {
    let id: TabID
    let worktreeID: WorktreeID
    let projectID: ProjectID
    let name: String?
  }

  private struct RenameWorktreeParams: Encodable, Sendable {
    let id: WorktreeID
    let projectID: ProjectID
    let name: String
  }

  private struct SetWorktreePinnedParams: Encodable, Sendable {
    let id: WorktreeID
    let projectID: ProjectID
    let pinned: Bool
  }

  private struct ArchiveWorktreeParams: Encodable, Sendable {
    let id: WorktreeID
    let projectID: ProjectID
  }

  private struct TabLocatorParams: Encodable, Sendable {
    let id: TabID
    let worktreeID: WorktreeID
    let projectID: ProjectID
  }

  private struct PaneLocatorParams: Encodable, Sendable {
    let id: PaneID
    let tabID: TabID
    let worktreeID: WorktreeID
    let projectID: ProjectID
  }

  /// `hierarchy.activateTab` alone takes a bare UUID.
  private struct IDParams: Encodable, Sendable {
    let id: UUID
  }

  /// `{"id": {"raw": "<uuid>"}}`, the result of the create and split methods.
  private struct IDResult<ID: HierarchyID>: Decodable, Sendable {
    let id: ID
  }

  /// `terminal.sendInput` / `terminal.sendKey` params. The Mac declares
  /// these next to its handlers rather than in CodansIPC; the shapes are
  /// part of the stable wire contract the CLI also relies on.
  private struct SendInputParams: Encodable, Sendable {
    let paneID: PaneID
    let text: String
  }

  private struct SendKeyParams: Encodable, Sendable {
    let paneID: PaneID
    let key: IPC.TerminalNamedKey
  }

  /// Runs a unary call on the control connection. A control connection
  /// that died takes the session with it: closing the events connection
  /// ends the stream, so `ConnectionFeature` notices and reconnects
  /// instead of leaving every later call to fail against a dead socket.
  private func withControl<T>(_ call: (RemoteRPCClient) async throws -> T) async throws -> T {
    guard let control else { throw RemoteRPCClient.ClientError.connectionClosed }
    do {
      return try await call(control)
    } catch let error as RemoteRPCClient.ClientError {
      switch error {
      case .connectionClosed, .writeFailed:
        // A newer session may have replaced this one while the call ran.
        if self.control === control { await disconnect() }
      case .timeout:
        // A slow call and a dead connection look the same from here; one
        // cheap ping tells them apart. Only a dead one takes the session
        // down, so a slow `pane.read` does not cost a reconnect.
        if self.control === control, await !Self.answersPing(control), self.control === control {
          await disconnect()
        }
      default:
        break
      }
      throw error
    }
  }

  private static func answersPing(_ control: RemoteRPCClient) async -> Bool {
    do {
      _ = try await control.callRaw(.systemPing, params: [String: String](), timeout: pingTimeout)
      return true
    } catch {
      return false
    }
  }

  /// How long the liveness probe after a timed-out call may take.
  private static let pingTimeout: Duration = .seconds(3)

  private static func paneID(_ string: String) throws -> PaneID {
    PaneID(raw: try uuid(string))
  }

  private static func uuid(_ string: String) throws -> UUID {
    guard let uuid = UUID(uuidString: string) else {
      throw RemoteFailure(.other, "Invalid id \(string).")
    }
    return uuid
  }

  /// Sent in `system.hello`; the Mac refuses a different major version.
  private static let clientVersion =
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
}
