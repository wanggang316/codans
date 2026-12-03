import CodansCore
import CodansIPC
import Foundation
import Testing

@testable import Codans

/// `hierarchy.listFiles`: one directory of a project's working tree, and
/// nothing outside it.
@MainActor
struct HierarchyHandlersListFilesTests {
  private struct Fixture {
    let handlers: HierarchyHandlers
    let projectID: ProjectID
    let worktreeID: WorktreeID
    let root: URL
    let outside: URL
  }

  /// A main checkout with `Sources/App.swift`, `README.md`, `.git/` and a
  /// link `escape` to a directory outside it; a second worktree with
  /// `only-here.txt`.
  private func makeFixture() throws -> Fixture {
    let files = FileManager.default
    let base = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("codans-list-files-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("repo", isDirectory: true)
    let tree = base.appendingPathComponent("tree", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    for directory in [root.appendingPathComponent("Sources"), root.appendingPathComponent(".git"), tree, outside] {
      try files.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    for file in [
      root.appendingPathComponent("Sources/App.swift"), root.appendingPathComponent("README.md"),
      tree.appendingPathComponent("only-here.txt"), outside.appendingPathComponent("secret.txt"),
    ] {
      try Data().write(to: file)
    }
    try files.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)

    let projectID = ProjectID()
    let worktreeID = WorktreeID()
    let project = Project(
      id: projectID, name: "repo", rootPath: root.path, gitRoot: root.path,
      worktrees: [
        Worktree(name: "repo", path: root.path, branch: "main"),
        Worktree(id: worktreeID, name: "tree", path: tree.path, branch: "tree"),
      ])
    let manager = HierarchyManager(
      catalog: Catalog(projects: [project]),
      store: CatalogStore(fileURL: base.appendingPathComponent("catalog.json")),
      runtime: FakeHierarchyRuntime())
    return Fixture(
      handlers: HierarchyHandlers(manager: manager), projectID: projectID, worktreeID: worktreeID, root: root,
      outside: outside)
  }

  private func list(
    _ fixture: Fixture, worktreeID: WorktreeID? = nil, path: String? = nil
  ) async throws -> RouterOutcome {
    await fixture.handlers.listFiles(
      try JSONValue.encoded(IPC.FileListRequest(projectID: fixture.projectID, worktreeID: worktreeID, path: path)))
  }

  private func decode(_ outcome: RouterOutcome) throws -> IPC.FileListResponse {
    guard case .unary(let value) = outcome else {
      Issue.record("expected unary response, got \(outcome)")
      throw CancellationError()
    }
    return try value.decoded(as: IPC.FileListResponse.self)
  }

  @Test
  func theRootListsDirectoriesFirstWithoutGit() async throws {
    let fixture = try makeFixture()
    let response = try decode(try await list(fixture))
    #expect(response.path.isEmpty)
    #expect(
      response.entries == [
        IPC.FileEntry(name: "Sources", isDirectory: true),
        IPC.FileEntry(name: "escape", isDirectory: false),
        IPC.FileEntry(name: "README.md", isDirectory: false),
      ])
    #expect(!response.isTruncated)
  }

  @Test
  func aSubdirectoryAndAWorktreeAreListed() async throws {
    let fixture = try makeFixture()
    let sources = try decode(try await list(fixture, path: "Sources/"))
    #expect(sources.path == "Sources")
    #expect(sources.entries.map(\.name) == ["App.swift"])
    let tree = try decode(try await list(fixture, worktreeID: fixture.worktreeID))
    #expect(tree.entries.map(\.name) == ["only-here.txt"])
  }

  @Test
  func aPathThatLeavesTheTreeIsRefused() async throws {
    let fixture = try makeFixture()
    for path in ["..", "Sources/../..", "/etc", fixture.outside.path, "escape"] {
      guard case .failed(.invalidParams) = try await list(fixture, path: path) else {
        Issue.record("expected invalidParams for \(path)")
        continue
      }
    }
  }

  @Test
  func aMissingDirectoryProjectOrWorktreeIsNotFound() async throws {
    let fixture = try makeFixture()
    guard case .failed(.notFound) = try await list(fixture, path: "nope") else {
      Issue.record("expected notFound for a missing directory")
      return
    }
    guard case .failed(.notFound) = try await list(fixture, worktreeID: WorktreeID()) else {
      Issue.record("expected notFound for an unknown worktree")
      return
    }
    let unknown = await fixture.handlers.listFiles(
      try JSONValue.encoded(IPC.FileListRequest(projectID: ProjectID())))
    guard case .failed(.notFound) = unknown else {
      Issue.record("expected notFound for an unknown project")
      return
    }
  }
}
