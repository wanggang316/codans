import CodansCore
import CodansIPC
import Foundation
import Testing

@testable import Codans

/// `agent.listSkills`: the start directory it reads for each target, and
/// the calls it returns.
@MainActor
struct AgentHandlersSkillsTests {
  private struct Read: Equatable {
    var projectStart: String?
    var newWorktree: NewWorktreeSource?
  }

  private final class Recorder: @unchecked Sendable {
    var reads: [Read] = []
  }

  private let projectID = ProjectID(raw: UUID())
  private let folderID = ProjectID(raw: UUID())
  private let featureID = WorktreeID(raw: UUID())
  private let claude = AgentProfile(kind: .claudeCode)
  private let codex = AgentProfile(kind: .codex, name: "Build")

  private func makeHandlers(recorder: Recorder) -> AgentHandlers {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AgentHandlersSkillsTests-\(UUID().uuidString).json")
    let store = SettingsStore(fileURL: url)
    store.mutateAgents { $0.profiles = [claude, codex] }
    let catalog = Catalog(projects: [
      Project(
        id: projectID, name: "repo", rootPath: "/tmp/list-skills/repo", gitRoot: "/tmp/list-skills/repo",
        worktrees: [
          Worktree(name: "repo", path: "/tmp/list-skills/repo", branch: "main"),
          Worktree(id: featureID, name: "feature", path: "/tmp/list-skills/feature", branch: "feature"),
        ]),
      Project(
        id: folderID, name: "notes", rootPath: "/tmp/list-skills/notes",
        worktrees: [Worktree(name: "notes", path: "/tmp/list-skills/notes")]),
    ])
    var hierarchy = HierarchyClient.testValue
    hierarchy.snapshot = { catalog }
    let skills = AgentSkillClient(
      load: { _, projectStart, newWorktree in
        recorder.reads.append(
          Read(projectStart: projectStart?.path, newWorktree: newWorktree))
        return [
          AgentSkillEntry(
            name: "review", summary: "Review a change", source: .user,
            url: URL(fileURLWithPath: "/tmp/list-skills/home/review"))
        ]
      },
      loadRemote: { _, _, _, _ in .success([]) })
    return AgentHandlers(settings: store, hierarchy: hierarchy, installation: nil, skillClient: skills)
  }

  @Test
  func anExistingWorktreeIsReadInPlace() async throws {
    let recorder = Recorder()
    let response = try await makeHandlers(recorder: recorder).listSkills(
      IPC.AgentSkillsRequest(projectID: projectID, profile: claude.id.uuidString, worktreeID: featureID))

    #expect(recorder.reads.map(\.projectStart) == ["/tmp/list-skills/feature"])
    #expect(recorder.reads.first?.newWorktree == nil)
    #expect(response.skills == [IPC.AgentSkillSummary(name: "review", summary: "Review a change", call: "/review")])
    #expect(response.callPrefix == "/")
    #expect(!response.leadingOnly)
  }

  @Test
  func aNewWorktreeIsReadFromItsSourceRefAndCopySwitches() async throws {
    let recorder = Recorder()
    _ = try await makeHandlers(recorder: recorder).listSkills(
      IPC.AgentSkillsRequest(
        projectID: projectID, profile: claude.id.uuidString, sourceRef: "origin/main", copyIgnored: true))

    #expect(
      recorder.reads == [
        Read(
          projectStart: "/tmp/list-skills/repo",
          newWorktree: NewWorktreeSource(ref: "origin/main", copyIgnored: true, copyUntracked: false))
      ])
  }

  @Test
  func aFolderProjectHasNoNewWorktree() async throws {
    let recorder = Recorder()
    _ = try await makeHandlers(recorder: recorder).listSkills(
      IPC.AgentSkillsRequest(projectID: folderID, profile: claude.id.uuidString, sourceRef: "main"))

    #expect(recorder.reads == [Read(projectStart: "/tmp/list-skills/notes", newWorktree: nil)])
  }

  @Test
  func theCallFollowsTheAgentsOwnSpelling() async throws {
    let response = try await makeHandlers(recorder: Recorder()).listSkills(
      IPC.AgentSkillsRequest(projectID: projectID, profile: "Build", worktreeID: featureID))

    #expect(response.skills.map(\.call) == ["$review"])
    #expect(response.callPrefix == "$")
  }

  @Test
  func anUnknownProjectOrWorktreeIsNotFound() async {
    let handlers = makeHandlers(recorder: Recorder())
    await #expect(throws: IPCError.self) {
      try await handlers.listSkills(
        IPC.AgentSkillsRequest(projectID: ProjectID(raw: UUID()), profile: claude.id.uuidString))
    }
    await #expect(throws: IPCError.self) {
      try await handlers.listSkills(
        IPC.AgentSkillsRequest(
          projectID: projectID, profile: claude.id.uuidString, worktreeID: WorktreeID(raw: UUID())))
    }
  }
}
