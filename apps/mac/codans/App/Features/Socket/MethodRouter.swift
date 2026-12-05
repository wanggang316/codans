import CodansCore
import CodansIPC
import Foundation
import os

/// Dispatch target for a streaming request. Handlers that respond with
/// `.streaming` provide a subscribe closure that the connection drains
/// frame-by-frame until either side closes.
public enum RouterOutcome: Sendable {
  case unary(JSONValue)
  case streaming(@Sendable () -> AsyncStream<JSONValue>)
  case failed(IPCError)
}

/// Protocol-level router: consumes typed requests, produces typed results.
/// The `SocketConnection` actor owns the wire encoding; the router owns
/// the method-to-handler mapping.
@MainActor
public final class MethodRouter {
  private let systemHandlers: SystemHandlers
  private let hierarchyHandlers: HierarchyHandlers?
  private let terminalHandlers: TerminalHandlers?
  private let editorHandlers: EditorHandlers?
  private let projectHandlers: ProjectHandlers?
  private let agentHandlers: AgentHandlers?
  private let handoffHandlers: HandoffHandlers?
  private let workspaceHandlers: WorkspaceHandlers?
  private let eventHub: EventHub?
  private let terminalStreams: TerminalStreamRegistry?
  private let workflowHandlers: WorkflowHandlers?
  private let agentTranscripts: AgentTranscriptService?
  private let logger = Logger(subsystem: "com.gumpw.codans.ipc", category: "router")

  init(
    systemHandlers: SystemHandlers,
    hierarchyHandlers: HierarchyHandlers? = nil,
    terminalHandlers: TerminalHandlers? = nil,
    editorHandlers: EditorHandlers? = nil,
    projectHandlers: ProjectHandlers? = nil,
    agentHandlers: AgentHandlers? = nil,
    handoffHandlers: HandoffHandlers? = nil,
    workspaceHandlers: WorkspaceHandlers? = nil,
    eventHub: EventHub? = nil,
    terminalStreams: TerminalStreamRegistry? = nil,
    workflowHandlers: WorkflowHandlers? = nil,
    agentTranscripts: AgentTranscriptService? = nil
  ) {
    self.systemHandlers = systemHandlers
    self.hierarchyHandlers = hierarchyHandlers
    self.terminalHandlers = terminalHandlers
    self.editorHandlers = editorHandlers
    self.projectHandlers = projectHandlers
    self.agentHandlers = agentHandlers
    self.handoffHandlers = handoffHandlers
    self.workspaceHandlers = workspaceHandlers
    self.eventHub = eventHub
    self.terminalStreams = terminalStreams
    self.workflowHandlers = workflowHandlers
    self.agentTranscripts = agentTranscripts
  }

  /// Route one decoded request to the appropriate handler. The handshake
  /// verb `system.hello` is routed here alongside other `system.*` calls.
  /// Unknown methods produce `RouterOutcome.failed(.unknownMethod)`.
  ///
  /// `context` says who is calling. A remote caller outside the method's
  /// tier is refused here, before any handler runs, so authorization lives
  /// at exactly one choke point.
  public func route(_ request: IPC.Request, context: CallerContext = .local(peerPID: nil)) async -> RouterOutcome {
    logger.debug("route \(request.method.rawValue, privacy: .public) id=\(request.id, privacy: .public)")
    if let refusal = context.refusal(for: request) {
      if case .remote(let deviceID, let permission) = context {
        logger.notice(
          "refused \(request.method.rawValue, privacy: .public) for device \(deviceID.uuidString, privacy: .public) (\(permission.rawValue, privacy: .public))"
        )
      }
      return .failed(refusal)
    }
    if let outcome = await routeSystem(request, context: context) { return outcome }
    if let outcome = await routeHierarchy(request, peerPID: context.peerPID) { return outcome }
    if let outcome = await routePane(request) { return outcome }
    if let outcome = await routeTerminal(request) { return outcome }
    if let outcome = await routeEditor(request) { return outcome }
    if let outcome = routeProject(request) { return outcome }
    if let outcome = await routeAgent(request) { return outcome }
    if let outcome = await routeHandoff(request) { return outcome }
    if let outcome = await routeWorkspace(request) { return outcome }
    if let outcome = routeEvents(request) { return outcome }
    if let outcome = routeTerminalStream(request, context: context) { return outcome }
    if let outcome = await routeAgentTranscript(request, context: context) { return outcome }
    if let outcome = await routeWorkflow(request, context: context) { return outcome }
    return notWired(request.method)
  }

  /// `events.subscribe` — a streaming method. The subscription is
  /// registered here, on the main actor, so its snapshot reflects the state
  /// at the moment the request was served.
  private func routeEvents(_ request: IPC.Request) -> RouterOutcome? {
    guard request.method == .eventsSubscribe, let hub = eventHub else { return nil }
    let params: IPC.EventsSubscribeRequest
    do {
      params = try request.params.decoded(as: IPC.EventsSubscribeRequest.self)
    } catch {
      return .failed(.invalidParams(message: String(describing: error), path: ["topics"]))
    }
    let topics = params.resolvedTopics
    guard !topics.isEmpty else {
      return .failed(.invalidParams(message: "topics must not be empty", path: ["topics"]))
    }
    let subscription = hub.subscribe(topics: topics)
    return .streaming { subscription.jsonFrames() }
  }

  /// `agent.attachTranscript` (streaming) and `agent.readTranscript`: a
  /// pane's agent conversation as rows, read from the agent's own record.
  private func routeAgentTranscript(_ request: IPC.Request, context: CallerContext) async -> RouterOutcome? {
    guard let service = agentTranscripts else { return nil }
    switch request.method {
    case .agentAttachTranscript:
      guard request.stream else {
        return .failed(
          .invalidParams(message: "\(request.method.rawValue) requires stream: true on the request", path: nil))
      }
      let params: IPC.AgentAttachTranscriptRequest
      do {
        params = try request.params.decoded(as: IPC.AgentAttachTranscriptRequest.self)
      } catch {
        return .failed(.invalidParams(message: String(describing: error), path: ["paneID"]))
      }
      switch service.attach(params, caller: context.streamCallerKey) {
      case .success(let session):
        return .streaming { session.jsonFrames() }
      case .failure(let error):
        return .failed(error)
      }
    case .agentReadTranscript:
      return await Self.asyncOutcome {
        try await service.read(request.params.decoded(as: IPC.AgentReadTranscriptRequest.self))
      }
    default:
      return nil
    }
  }

  /// `pane.attachStream` — a live, read-only mirror of one pane. The
  /// session is opened here, on the main actor, so a pane that is gone or
  /// a caller over its stream limit gets an error instead of an empty
  /// stream.
  private func routeTerminalStream(_ request: IPC.Request, context: CallerContext) -> RouterOutcome? {
    if let outcome = routeTerminalSeat(request, context: context) { return outcome }
    guard request.method == .paneAttachStream, let registry = terminalStreams else { return nil }
    // A unary call would open a daemon connection nobody drains.
    guard request.stream else {
      return .failed(
        .invalidParams(message: "\(request.method.rawValue) requires stream: true on the request", path: nil))
    }
    let params: IPC.PaneAttachStreamRequest
    do {
      params = try request.params.decoded(as: IPC.PaneAttachStreamRequest.self)
    } catch {
      return .failed(.invalidParams(message: String(describing: error), path: ["paneID"]))
    }
    // Only a caller that may type gets a seat: a seat that leads resizes
    // the pane and carries input.
    let canType = context.remotePermission.map { $0 == .interactive } ?? true
    switch registry.attach(params, caller: context.streamCallerKey, canType: canType) {
    case .success(let session):
      return .streaming { session.jsonFrames() }
    case .failure(let error):
      return .failed(error)
    }
  }

  /// `pane.setStreamSize` / `pane.claimSize` / `pane.input`: the caller's
  /// terminal seat, opened with its stream. The remote tier already limits
  /// these to devices that may type.
  private func routeTerminalSeat(_ request: IPC.Request, context: CallerContext) -> RouterOutcome? {
    guard let registry = terminalStreams else { return nil }
    let caller = context.streamCallerKey
    let result: Result<Void, IPCError>
    do {
      switch request.method {
      case .paneSetStreamSize:
        result = registry.setSeatSize(try request.params.decoded(as: IPC.PaneSetStreamSizeRequest.self), caller: caller)
      case .paneClaimSize:
        result = registry.claimSize(try request.params.decoded(as: IPC.PaneClaimSizeRequest.self), caller: caller)
      case .paneInput:
        result = registry.input(try request.params.decoded(as: IPC.PaneInputRequest.self), caller: caller)
      default:
        return nil
      }
    } catch {
      return .failed(.invalidParams(message: String(describing: error), path: nil))
    }
    switch result {
    case .success: return .unary(.object([:]))
    case .failure(let error): return .failed(error)
    }
  }

  /// `workspace.*` adapter — typed handlers; `asyncOutcome` for the verbs
  /// that touch disk and git, `projectOutcome` for the read.
  private func routeWorkspace(_ request: IPC.Request) async -> RouterOutcome? {
    guard let h = workspaceHandlers else { return nil }
    switch request.method {
    case .workspaceCreate:
      return await Self.asyncOutcome {
        try await h.create(request.params.decoded(as: IPC.WorkspaceCreateRequest.self))
      }
    case .workspaceAdd:
      return await Self.asyncOutcome {
        try await h.add(request.params.decoded(as: IPC.WorkspaceAddRequest.self))
      }
    case .workspaceDrop:
      return await Self.asyncOutcome {
        try await h.drop(request.params.decoded(as: IPC.WorkspaceDropRequest.self))
      }
    case .workspaceRemove:
      return await Self.asyncOutcome {
        try await h.remove(request.params.decoded(as: IPC.WorkspaceRemoveRequest.self))
      }
    case .workspaceDescribe:
      return Self.projectOutcome {
        try h.describe(request.params.decoded(as: IPC.WorkspaceDescribeRequest.self))
      }
    case .workspaceCreateGroup:
      return await Self.asyncOutcome {
        try await h.createGroup(request.params.decoded(as: IPC.WorkspaceGroupCreateRequest.self))
      }
    case .workspaceCheckGroupDeletion:
      return await Self.asyncOutcome {
        try await h.checkGroupDeletion(request.params.decoded(as: IPC.WorkspaceGroupRequest.self))
      }
    case .workspaceDeleteGroup:
      return await Self.asyncOutcome {
        try await h.deleteGroup(request.params.decoded(as: IPC.WorkspaceGroupDeleteRequest.self))
      }
    default: return nil
    }
  }

  /// `pane.*` namespace — explicit-termination verbs that own the zmx
  /// daemon lifecycle. Lives next to `hierarchy.*` because both share
  /// `HierarchyHandlers`, but routed separately so the wire-namespace
  /// split (`pane.close` vs `hierarchy.closePane`) shows up in the
  /// dispatch surface.
  private func routePane(_ request: IPC.Request) async -> RouterOutcome? {
    guard let h = hierarchyHandlers else { return nil }
    switch request.method {
    case .paneClose: return await h.paneClose(request.params)
    case .paneInfo: return await h.paneInfo(request.params)
    case .paneRead: return await h.paneRead(request.params)
    default: return nil
    }
  }

  private func routeHierarchy(_ request: IPC.Request, peerPID: pid_t?) async -> RouterOutcome? {
    guard let h = hierarchyHandlers else { return nil }
    if let outcome = await routeHierarchyReads(request, peerPID: peerPID, handlers: h) {
      return outcome
    }
    if let outcome = await routeHierarchyMutations(request, handlers: h) { return outcome }
    if let outcome = await routeHierarchyLayout(request, handlers: h) { return outcome }
    if let outcome = await routeHierarchyTags(request, handlers: h) { return outcome }
    return nil
  }

  private func routeHierarchyReads(
    _ request: IPC.Request,
    peerPID: pid_t?,
    handlers h: HierarchyHandlers
  ) async -> RouterOutcome? {
    switch request.method {
    case .hierarchyListProjects: return await h.listProjects(request.params)
    case .hierarchyListWorktrees: return await h.listWorktrees(request.params)
    case .hierarchyListTabs: return await h.listTabs(request.params)
    case .hierarchyListPanes: return await h.listPanes(request.params)
    case .hierarchyListTags: return await h.listTags(request.params)
    case .hierarchyDescribeProject: return await h.describeProject(request.params)
    case .hierarchyDescribeWorktree: return await h.describeWorktree(request.params)
    case .hierarchyDescribeTab: return await h.describeTab(request.params)
    case .hierarchyDescribePane: return await h.describePane(request.params)
    case .hierarchyWorktreeOptions: return await h.worktreeOptions(request.params)
    case .hierarchyListFiles: return await h.listFiles(request.params)
    case .hierarchyResolveAlias: return await h.resolveAlias(request.params, peerPID: peerPID)
    default: return nil
    }
  }

  private func routeHierarchyMutations(
    _ request: IPC.Request,
    handlers h: HierarchyHandlers
  ) async -> RouterOutcome? {
    switch request.method {
    case .hierarchyAddProject: return await h.addProject(request.params)
    case .hierarchyRemoveProject: return await h.removeProject(request.params)
    case .hierarchyActivateWorktree: return await h.activateWorktree(request.params)
    case .hierarchyActivateTab: return await h.activateTab(request.params)
    case .hierarchyCreateWorktree: return await h.createWorktree(request.params)
    case .hierarchyRemoveWorktree: return await h.removeWorktree(request.params)
    case .hierarchyCreateTab: return await h.createTab(request.params)
    case .hierarchyCloseTab: return await h.closeTab(request.params)
    case .hierarchyOpenPane: return await h.openPane(request.params)
    case .hierarchyClosePane: return await h.closePane(request.params)
    case .hierarchyFocusPane: return await h.focusPane(request.params)
    case .hierarchySetPaneLabels: return await h.setPaneLabels(request.params)
    default: return nil
    }
  }

  /// Renames, prune, and split-tree verbs (split, resize, zoom) — the
  /// sidebar / context-menu actions, kept out of `routeHierarchyMutations`
  /// for the same reason the tag verbs are.
  private func routeHierarchyLayout(
    _ request: IPC.Request,
    handlers h: HierarchyHandlers
  ) async -> RouterOutcome? {
    switch request.method {
    case .hierarchyRenameProject: return await h.renameProject(request.params)
    case .hierarchyRenameWorktree: return await h.renameWorktree(request.params)
    case .hierarchySetWorktreePinned: return await h.setWorktreePinned(request.params)
    case .hierarchyArchiveWorktree: return await h.archiveWorktree(request.params)
    case .hierarchyRenameTab: return await h.renameTab(request.params)
    case .hierarchyPruneWorktrees: return await h.pruneWorktrees(request.params)
    case .hierarchySplitPane: return await h.splitPane(request.params)
    case .hierarchyResizePane: return await h.resizePane(request.params)
    case .hierarchyZoomPane: return await h.zoomPane(request.params)
    case .hierarchyUnzoomPane: return await h.unzoomPane(request.params)
    default: return nil
    }
  }

  /// Tag-scoped mutations. Lives in its own sub-router so the switch in
  /// `routeHierarchyMutations` doesn't grow unbounded.
  private func routeHierarchyTags(
    _ request: IPC.Request,
    handlers h: HierarchyHandlers
  ) async -> RouterOutcome? {
    switch request.method {
    case .hierarchyCreateTag: return await h.createTag(request.params)
    case .hierarchyRenameTag: return await h.renameTag(request.params)
    case .hierarchyRecolorTag: return await h.recolorTag(request.params)
    case .hierarchyRemoveTag: return await h.removeTag(request.params)
    case .hierarchySetProjectTags: return await h.setProjectTags(request.params)
    case .hierarchySetActiveTagFilter: return await h.setActiveTagFilter(request.params)
    default: return nil
    }
  }

  /// `editor.*` adapter. `EditorHandlers` exposes typed methods so tests
  /// can invoke them directly with `EditorOpenRequest` etc.; the router
  /// decodes `request.params`, invokes the matching method, and re-encodes
  /// the typed response.
  private func routeEditor(_ request: IPC.Request) async -> RouterOutcome? {
    guard let h = editorHandlers else { return nil }
    switch request.method {
    case .editorDescribe:
      let response = await h.describe()
      return Self.encodeUnary(response)
    case .editorOpen:
      do {
        let params = try request.params.decoded(as: EditorOpenRequest.self)
        let response = try await h.open(params)
        return Self.encodeUnary(response)
      } catch let error as EditorIPCError {
        return .failed(Self.mapEditorIPCError(error))
      } catch let error as DecodingError {
        return .failed(.invalidParams(message: String(describing: error), path: nil))
      } catch {
        return .failed(.internal(String(describing: error)))
      }
    case .editorSetGlobalDefault:
      do {
        let params = try request.params.decoded(as: EditorSetGlobalDefaultRequest.self)
        let response = h.setGlobalDefault(params)
        return Self.encodeUnary(response)
      } catch let error as DecodingError {
        return .failed(.invalidParams(message: String(describing: error), path: nil))
      } catch {
        return .failed(.internal(String(describing: error)))
      }
    case .editorSetProjectDefault:
      do {
        let params = try request.params.decoded(as: EditorSetProjectDefaultRequest.self)
        let response = try h.setProjectDefault(params)
        return Self.encodeUnary(response)
      } catch let error as EditorIPCError {
        return .failed(Self.mapEditorIPCError(error))
      } catch let error as DecodingError {
        return .failed(.invalidParams(message: String(describing: error), path: nil))
      } catch {
        return .failed(.internal(String(describing: error)))
      }
    default: return nil
    }
  }

  /// `project.*` adapter. `ProjectHandlers` throws `IPCError` directly (it is
  /// the only wire-error type these methods produce), so the catch chain is
  /// flatter than `routeEditor`'s — no app-tier error translation, just a
  /// `DecodingError` → `invalidParams` rescue and a programmer-error backstop.
  private func routeProject(_ request: IPC.Request) -> RouterOutcome? {
    guard let h = projectHandlers else { return nil }
    switch request.method {
    case .projectListScripts:
      return Self.projectOutcome {
        try h.listScripts(request.params.decoded(as: ProjectHandlers.ListScriptsRequest.self))
      }
    case .projectAddScript:
      return Self.projectOutcome {
        try h.addScript(request.params.decoded(as: ProjectHandlers.AddScriptRequest.self))
      }
    case .projectUpdateScript:
      return Self.projectOutcome {
        try h.updateScript(request.params.decoded(as: ProjectHandlers.UpdateScriptRequest.self))
      }
    case .projectRemoveScript:
      return Self.projectOutcome {
        try h.removeScript(request.params.decoded(as: ProjectHandlers.RemoveScriptRequest.self))
      }
    default: return nil
    }
  }

  /// `agent.*` adapter — same flat catch chain as `project.*`, with the
  /// async `launch` going through `asyncOutcome`.
  private func routeAgent(_ request: IPC.Request) async -> RouterOutcome? {
    guard let h = agentHandlers else { return nil }
    switch request.method {
    case .agentListProfiles:
      return Self.projectOutcome { h.listProfiles() }
    case .agentListSkills:
      return await Self.asyncOutcome {
        try await h.listSkills(request.params.decoded(as: IPC.AgentSkillsRequest.self))
      }
    case .agentLaunch:
      return await Self.asyncOutcome {
        try await h.launch(request.params.decoded(as: IPC.AgentLaunchRequest.self))
      }
    case .agentListStates:
      return Self.projectOutcome { try h.listStates() }
    case .agentWait:
      return await Self.asyncOutcome {
        try await h.wait(request.params.decoded(as: IPC.AgentWaitRequest.self))
      }
    default: return nil
    }
  }

  /// `handoff.*` adapter. Both verbs share one request shape; the handler
  /// enforces the per-verb fields.
  private func routeHandoff(_ request: IPC.Request) async -> RouterOutcome? {
    guard let h = handoffHandlers else { return nil }
    switch request.method {
    case .handoffSave:
      return await Self.asyncOutcome {
        try await h.save(request.params.decoded(as: IPC.HandoffRequest.self))
      }
    case .handoffTo:
      return await Self.asyncOutcome {
        try await h.to(request.params.decoded(as: IPC.HandoffRequest.self))
      }
    default: return nil
    }
  }

  /// `workflow.*` adapter. The caller's pid reaches every verb: the
  /// caller's pane is attributed from it when the CLI ran without
  /// `CODANS_PANE_ID`. Remote callers never get here (`localOnly` tier).
  private func routeWorkflow(_ request: IPC.Request, context: CallerContext) async -> RouterOutcome? {
    guard let h = workflowHandlers else { return nil }
    let peerPID = context.peerPID
    switch request.method {
    case .workflowList:
      return Self.projectOutcome {
        try h.list(request.params.decoded(as: IPC.WorkflowListRequest.self), peerPID: peerPID)
      }
    case .workflowRun:
      return await Self.asyncOutcome {
        try await h.run(request.params.decoded(as: IPC.WorkflowRunRequest.self), peerPID: peerPID)
      }
    case .workflowStatus:
      return Self.projectOutcome {
        try h.status(request.params.decoded(as: IPC.WorkflowStatusRequest.self), peerPID: peerPID)
      }
    case .workflowDeliver:
      return await Self.asyncOutcome {
        try await h.deliver(request.params.decoded(as: IPC.WorkflowDeliverRequest.self), peerPID: peerPID)
      }
    case .workflowResolve:
      return Self.projectOutcome {
        try h.resolve(request.params.decoded(as: IPC.WorkflowResolveRequest.self), peerPID: peerPID)
      }
    case .workflowCancel:
      return Self.projectOutcome {
        try h.cancel(request.params.decoded(as: IPC.WorkflowCancelRequest.self), peerPID: peerPID)
      }
    case .workflowListRuns:
      return Self.projectOutcome {
        try h.listRuns(request.params.decoded(as: IPC.WorkflowListRunsRequest.self), peerPID: peerPID)
      }
    default: return nil
    }
  }

  /// Shared adapter for the `project.*` methods: encode the typed response,
  /// passing a handler `IPCError` straight through, mapping a `DecodingError`
  /// to `invalidParams`, and any other throw to a programmer-error `internal`.
  private static func projectOutcome(_ body: () throws -> some Encodable) -> RouterOutcome {
    do {
      return encodeUnary(try body())
    } catch let error as IPCError {
      return .failed(error)
    } catch let error as DecodingError {
      return .failed(.invalidParams(message: String(describing: error), path: nil))
    } catch {
      return .failed(.internal(String(describing: error)))
    }
  }

  /// `projectOutcome` for handlers that await (agent launch, handoff).
  private static func asyncOutcome(_ body: () async throws -> some Encodable) async -> RouterOutcome {
    do {
      return encodeUnary(try await body())
    } catch let error as IPCError {
      return .failed(error)
    } catch let error as DecodingError {
      return .failed(.invalidParams(message: String(describing: error), path: nil))
    } catch {
      return .failed(.internal(String(describing: error)))
    }
  }

  /// Encodes a typed response into a `RouterOutcome.unary(JSONValue)`. Encode
  /// failure is programmer error (DTOs are always Codable) — surface as
  /// `.internal` rather than crashing the connection.
  private static func encodeUnary<T: Encodable>(_ value: T) -> RouterOutcome {
    do {
      return .unary(try JSONValue.encoded(value))
    } catch {
      return .failed(.internal("encode failed: \(error)"))
    }
  }

  /// Maps an `EditorIPCError` to an `IPCError`. `unknownProject` carries caller-facing
  /// semantics → `notFound`. `notADirectory` is a caller input error → `invalidParams`.
  /// Launch / not-installed failures → `.unsupported(reason:)` so the CLI's existing
  /// `unsupported` exit code (4) surfaces them.
  private static func mapEditorIPCError(_ error: EditorIPCError) -> IPCError {
    switch error {
    case .unknownProject:
      return .notFound(kind: "project", id: "")
    case .notADirectory:
      return .invalidParams(
        message: "\(error.rawValue): \(error.shortMessage)",
        path: ["path"]
      )
    case .notInstalled, .launchFailed:
      return .unsupported(reason: "\(error.rawValue): \(error.shortMessage)")
    }
  }

  private func routeTerminal(_ request: IPC.Request) async -> RouterOutcome? {
    guard let t = terminalHandlers else { return nil }
    switch request.method {
    case .terminalSendInput: return await t.sendInput(request.params)
    case .terminalSendKey: return await t.sendKey(request.params)
    case .terminalSendEvents: return await t.sendEvents(request.params)
    case .terminalSendRawBytes: return await t.sendRawBytes(request.params)
    case .terminalBroadcastInput: return await t.broadcastInput(request.params)
    case .terminalReadText: return await t.readText(request.params)
    case .terminalResetPane: return await t.resetPane(request.params)
    default: return nil
    }
  }

  private func routeSystem(_ request: IPC.Request, context: CallerContext) async -> RouterOutcome? {
    switch request.method {
    case .systemHello:
      return await systemHandlers.hello(request.params, remotePermission: context.remotePermission)
    case .systemPing: return await systemHandlers.ping(request.params)
    case .systemVersion: return await systemHandlers.version(request.params)
    case .systemStatus: return await systemHandlers.status(request.params)
    case .systemQuit: return await systemHandlers.quit(request.params)
    // Non-system methods fall through to the next sub-router. A future
    // `system.*` case landing in this router would silently reach
    // `notWired(.unsupported)` without this branch.
    default: return nil
    }
  }

  private func notWired(_ method: IPC.Method) -> RouterOutcome {
    .failed(.unsupported(reason: "method \(method.rawValue) not wired in this build"))
  }
}
