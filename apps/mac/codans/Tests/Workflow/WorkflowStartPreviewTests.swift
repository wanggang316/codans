import CodansCore
import CodansIPC
import ComposableArchitecture
import Foundation
import Testing

@testable import Codans

/// Exercise the panel's Run action through live discovery, admission and the
/// engine, with only temporary files and the IPC harness's fake effects.
@MainActor
struct WorkflowStartPreviewTests {
  typealias Harness = WorkflowHandlersTests.Harness

  private static let original = """
    name: Example
    inputs:
      topic: {type: string}
    steps:
      - notify: Original
    """

  private func makeClient(_ harness: Harness) -> WorkflowStartClient {
    let context = harness.admission.context
    return WorkflowStartClient.live(
      discovery: context.discovery, admission: harness.admission, engine: harness.engine,
      settings: harness.settings, registry: harness.registry, catalog: { context.catalog() },
      workflowCatalog: WorkflowCatalogStore(discovery: context.discovery),
      paneHandles: { [:] }, agentKind: { context.agentKind($0) })
  }

  private func openPanel(
    _ harness: Harness, configure: (inout WorkflowStartClient) -> Void = { _ in }
  ) throws -> StoreOf<WorkflowStartFeature> {
    let context = harness.admission.context
    var client = makeClient(harness)
    configure(&client)
    let project = try #require(context.catalog().projects.first)
    let worktree = try #require(project.worktrees.first)
    let entry = try #require(client.catalog(worktree.path).first)
    let state = try #require(
      WorkflowStartFeature.State.make(
        entry: entry,
        source: .init(
          projectID: project.id, worktreeID: worktree.id, worktreeName: worktree.name,
          worktreePath: worktree.path),
        agents: client.agentSettings(), workflows: client.workflowSettings(),
        panes: client.freeAgentPanes(worktree.id)))
    return Store(initialState: state) {
      WorkflowStartFeature()
    } withDependencies: {
      $0[WorkflowStartClient.self] = client
    }
  }

  @Test(arguments: [false, true])
  func aNewRevisionOrIdenticalRepositoryOverrideRequiresAnotherRun(override: Bool) async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let panel = try openPanel(harness)
    panel.send(.setInput(name: "topic", text: "keep me"))
    let directory = override ? WorkflowDiscovery.repositoryDirectory(worktreeRoot: harness.root) : harness.workflows
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "sample.workflow.yaml")
    let yaml = override ? Self.original : Self.original.replacingOccurrences(of: "Original", with: "Updated")
    try yaml.write(to: file, atomically: true, encoding: .utf8)

    await panel.send(.runTapped).finish()

    #expect(harness.engine.activeRuns.isEmpty)
    #expect(harness.engine.finishedRuns.isEmpty)
    #expect(harness.world.notifications.isEmpty)
    #expect(panel.entry.scope == (override ? .repo : .user))
    #expect(panel.entry.path == file.path(percentEncoded: false))
    #expect(panel.entry.yaml == yaml)
    #expect(panel.entry.sha256 == WorkflowDiscovery.sha256(of: Data(yaml.utf8)))
    #expect(panel.inputs.first?.text == "keep me")
    #expect(panel.message?.contains(panel.entry.path) == true)
    #expect(panel.trust == nil)
    #expect(panel.canRun)

    await panel.send(.runTapped).finish()

    #expect(harness.engine.finishedRuns.map(\.entry) == [panel.entry])
    #expect(harness.engine.finishedRuns.first?.run.configuration.definition == panel.definition)
  }

  @Test
  func unchangedRunFreezesAdmissionWhileTheCLIStillResolvesByID() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let file = harness.workflows.appending(path: "sample.workflow.yaml")
    let revision = Self.original.replacingOccurrences(of: "Original", with: "Updated")
    let panel = try openPanel(harness) { client in
      let start = client.start
      client.start = { configuration, entry in
        try revision.write(to: file, atomically: true, encoding: .utf8)
        return try await start(configuration, entry)
      }
    }
    panel.send(.setInput(name: "topic", text: "example"))
    await panel.send(.runTapped).finish()
    let session = try #require(harness.engine.finishedRuns.first)
    #expect(session.entry == panel.entry)
    #expect(session.run.configuration.definition == panel.definition)
    let copy = WorkflowRunLayout.definitionURL(
      runDirectory: URL(fileURLWithPath: session.run.configuration.runDirectory))
    #expect(try Data(contentsOf: copy) == Data(Self.original.utf8))

    let result = try await harness.handlers.run(
      IPC.WorkflowRunRequest(workflow: "sample", worktreeID: harness.worktreeID, inputs: ["topic": "CLI"]),
      peerPID: nil)
    #expect(harness.engine.session(for: result.runID)?.entry.yaml == revision)
    #expect(session.entry.yaml == Self.original)
  }

  @Test
  func aChangedFormDropsIncompatibleValuesAndValidatesNewRequirements() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let panel = try openPanel(harness)
    panel.send(.setInput(name: "topic", text: "invalid number"))
    let changed = """
      name: Revised
      inputs:
        topic: {type: number, min: 1, default: 2}
        notes: {type: string, required: true}
      steps:
        - notify: Revised
      """
    try changed.write(to: harness.workflows.appending(path: "sample.workflow.yaml"), atomically: true, encoding: .utf8)

    await panel.send(.runTapped).finish()
    #expect(panel.workflowName == "Revised")
    #expect(panel.inputs.map(\.text) == ["2", ""])
    #expect(!panel.canRun)
    #expect(harness.engine.activeRuns.isEmpty && harness.engine.finishedRuns.isEmpty)
  }

  private static let command = "name: Review\nsteps:\n  - run: synthetic-step\n"

  private func writeRepositoryCommand(_ harness: Harness) throws -> URL {
    let directory = WorkflowDiscovery.repositoryDirectory(worktreeRoot: harness.root)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "sample.workflow.yaml")
    try Self.command.write(to: file, atomically: true, encoding: .utf8)
    return file
  }

  @Test
  func trustTracksTheReviewedBytesEvenIfTheFileChangesOnTheCard() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let panel = try openPanel(harness)
    panel.send(.setInput(name: "topic", text: "draft"))
    let file = try writeRepositoryCommand(harness)
    let yaml = Self.command

    await panel.send(.runTapped).finish()
    #expect(panel.entry.scope == .repo)
    #expect(panel.inputs.isEmpty)
    #expect(panel.trust == nil)
    #expect(harness.settings.settings.workflows.trusted.isEmpty)

    await panel.send(.runTapped).finish()
    let card = try #require(panel.trust)
    #expect(card.path == file.path(percentEncoded: false))
    #expect(card.commands == ["synthetic-step"])
    #expect(card.sha256 == WorkflowDiscovery.sha256(of: Data(yaml.utf8)))

    // A comment changes the bytes even though the parsed definition is identical.
    let edited = yaml + "# revised\n"
    try edited.write(to: file, atomically: true, encoding: .utf8)
    await panel.send(.trustAndRunTapped).finish()
    #expect(harness.settings.settings.workflows.trusted.isEmpty)
    #expect(harness.engine.activeRuns.isEmpty && harness.engine.finishedRuns.isEmpty)
    #expect(panel.entry.yaml == edited)
    #expect(panel.trust == nil)

    await panel.send(.runTapped).finish()
    let reviewed = try #require(panel.trust)
    #expect(reviewed.sha256 == WorkflowDiscovery.sha256(of: Data(edited.utf8)))
    await panel.send(.trustAndRunTapped).finish()
    let grants = harness.settings.settings.workflows
    #expect(grants.isTrusted(path: card.path, sha256: reviewed.sha256))
    #expect(!grants.isTrusted(path: card.path, sha256: card.sha256))
    await WorkflowHandlersTests.settle { harness.engine.activeRuns.isEmpty }
    #expect(harness.engine.finishedRuns.map(\.entry.yaml) == [edited])
  }

  @Test
  func cancellingBeforeAdmissionReturnsDiscardsTheResult() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    final class Presentation {
      weak var panel: StoreOf<WorkflowStartFeature>?
      var returned = false
    }
    let presentation = Presentation()
    let panel = try openPanel(harness) { client in
      let admit = client.admit
      client.admit = { request in
        let result = try admit(request)
        presentation.panel?.send(.cancelTapped)
        presentation.returned = true
        return result
      }
    }
    presentation.panel = panel
    panel.send(.setInput(name: "topic", text: "test"))
    await panel.send(.runTapped).finish()
    #expect(presentation.returned)
    #expect(!panel.isStarting)
    #expect(harness.engine.activeRuns.isEmpty && harness.engine.finishedRuns.isEmpty)
    #expect(harness.world.notifications.isEmpty)
  }

  private func openFromAgentsView(_ harness: Harness) -> StoreOf<RootFeature> {
    let context = harness.admission.context
    let client = makeClient(harness)
    let settings = context.settings()
    let root = Store(initialState: RootFeature.State()) {
      RootFeature()
    } withDependencies: {
      $0.hierarchyClient.snapshot = { context.catalog() }
      $0.hierarchyClient.addressOf = { context.addressOf($0) }
      $0[SettingsWriter.self].readSnapshotSync = { settings }
      $0[WorkflowStartClient.self] = client
      $0.continuousClock = ImmediateClock()
    }
    root.send(.agentState(.runWorkflowTapped(harness.paneID, workflowID: "sample")))
    return root
  }

  @Test
  func agentsViewKeepsThePanelOpenUntilTheRefreshedRunIsConfirmed() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let root = openFromAgentsView(harness)
    #expect(root.workflowStart?.source.paneID == harness.paneID)
    root.send(.workflowStart(.presented(.setInput(name: "topic", text: "keep"))))
    let yaml = Self.original.replacingOccurrences(of: "Example", with: "Revised")
    try yaml.write(to: harness.workflows.appending(path: "sample.workflow.yaml"), atomically: true, encoding: .utf8)

    await root.send(.workflowStart(.presented(.runTapped))).finish()
    #expect(root.workflowStart?.workflowName == "Revised")
    #expect(harness.engine.finishedRuns.isEmpty)
    await root.send(.workflowStart(.presented(.runTapped))).finish()
    #expect(root.workflowStart == nil)
    #expect(harness.engine.finishedRuns.map(\.name) == ["Revised"])
  }

  nonisolated enum Close: CaseIterable { case cancel, delegate, dismiss }

  @Test(arguments: Close.allCases, [false, true])
  func closingAndReopeningBeforeTheEffectStartsDiscardsQueuedWork(close: Close, trust: Bool) async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    if trust { _ = try writeRepositoryCommand(harness) }
    let root = openFromAgentsView(harness)
    if trust {
      await root.send(.workflowStart(.presented(.runTapped))).finish()
      try #require(root.workflowStart?.trust != nil)
    } else {
      root.send(.workflowStart(.presented(.setInput(name: "topic", text: "example"))))
      try #require(root.workflowStart?.canRun == true)
    }
    let task = root.send(.workflowStart(.presented(trust ? .trustAndRunTapped : .runTapped)))
    switch close {
    case .cancel: root.send(.workflowStart(.presented(.cancelTapped)))
    case .delegate: root.send(.workflowStart(.presented(.delegate(.dismiss))))
    case .dismiss: root.send(.workflowStart(.dismiss))
    }
    #expect(root.workflowStart == nil)
    root.send(.agentState(.runWorkflowTapped(harness.paneID, workflowID: "sample")))
    await task.finish()
    #expect(root.workflowStart?.isStarting == false)
    #expect(root.workflowStart?.message == nil)
    #expect(harness.settings.settings.workflows.trusted.isEmpty)
    #expect(harness.engine.activeRuns.isEmpty && harness.engine.finishedRuns.isEmpty)
  }

  @Test
  func aRemovedIDCannotHandTheDraftToADisplayNameMatch() async throws {
    let harness = try WorkflowHandlersTests.makeHarness(files: ["sample": Self.original])
    defer { try? FileManager.default.removeItem(at: harness.root.deletingLastPathComponent()) }
    let panel = try openPanel(harness)
    panel.send(.setInput(name: "topic", text: "draft"))
    try FileManager.default.removeItem(at: harness.workflows.appending(path: "sample.workflow.yaml"))
    let other = Self.original.replacingOccurrences(of: "Example", with: "sample")
    try other.write(to: harness.workflows.appending(path: "other.workflow.yaml"), atomically: true, encoding: .utf8)

    await panel.send(.runTapped).finish()
    #expect(panel.entry.id == "sample")
    #expect(panel.message?.contains("no longer available") == true)
    #expect(harness.engine.activeRuns.isEmpty && harness.engine.finishedRuns.isEmpty)
  }
}
