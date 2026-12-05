import Foundation
import Testing

@testable import CodansCore

struct NavigationHistoryFileTests {
  private func makeURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("navigation-history-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("navigation-history.json")
  }

  private func history(_ result: VersionedFile.LoadResult<NavigationHistory>) -> NavigationHistory? {
    if case .loaded(let history) = result { return history }
    return nil
  }

  private func entries(_ count: Int) -> [NavigationHistory.Entry] {
    (0..<count).map { _ in NavigationHistory.Entry(projectID: ProjectID(), worktreeID: WorktreeID()) }
  }

  private func backups(near url: URL) -> [String] {
    let directory = url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    return (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
  }

  @Test
  func missingFileLoadsEmpty() throws {
    let url = try makeURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    #expect(history(NavigationHistoryFile.load(from: url)) == .empty)
  }

  @Test
  func saveThenLoadRoundTripsBothStacks() throws {
    let url = try makeURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let original = NavigationHistory(
      back: entries(3) + [NavigationHistory.Entry(projectID: nil, worktreeID: WorktreeID())],
      forward: entries(2)
    )
    try NavigationHistoryFile.save(original, to: url)

    #expect(history(NavigationHistoryFile.load(from: url)) == original)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    #expect(object?["version"] as? Int == NavigationHistoryFile.currentVersion)
  }

  @Test
  func corruptFileLoadsEmptyAndIsBackedUp() throws {
    let url = try makeURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    try Data("{ not json".utf8).write(to: url)
    #expect(history(NavigationHistoryFile.load(from: url)) == .empty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(backups(near: url).contains { $0.contains("corrupt") })

    // The next save writes a valid file in its place.
    let next = NavigationHistory(back: entries(1), forward: [])
    try NavigationHistoryFile.save(next, to: url)
    #expect(history(NavigationHistoryFile.load(from: url)) == next)
  }

  @Test
  func newerVersionFileLoadsEmptyAndIsBackedUp() throws {
    let url = try makeURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    try Data(#"{"version": 99, "entries": {"stacks": []}}"#.utf8).write(to: url)
    #expect(history(NavigationHistoryFile.load(from: url)) == .empty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(backups(near: url).contains { $0.contains("unsupported") })
  }

  @Test
  func loadAndSaveCapEachStackKeepingTheNewest() throws {
    let url = try makeURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let back = entries(NavigationHistory.cap + 5)
    let forward = entries(NavigationHistory.cap + 1)
    // Write an over-cap file directly, as an older or hand-edited file could be.
    try VersionedFile.write(
      NavigationHistory(back: back, forward: forward), to: url, version: NavigationHistoryFile.currentVersion)

    let loaded = try #require(history(NavigationHistoryFile.load(from: url)))
    #expect(loaded.back == Array(back.suffix(NavigationHistory.cap)))
    #expect(loaded.forward == Array(forward.suffix(NavigationHistory.cap)))

    try NavigationHistoryFile.save(NavigationHistory(back: back, forward: forward), to: url)
    let saved = try #require(history(NavigationHistoryFile.load(from: url)))
    #expect(saved.back.count == NavigationHistory.cap)
    #expect(saved.back.first == back[5])
  }

  @Test
  func pruneDropsUnknownWorktreesAndKeepsArchivedOnes() {
    let projectID = ProjectID()
    let live = Worktree(name: "live", path: "/tmp/live")
    let archived = Worktree(name: "old", path: "/tmp/old", archived: true)
    let deleted = WorktreeID()
    let catalog = Catalog(projects: [
      Project(id: projectID, name: "p", rootPath: "/tmp/live", worktrees: [live, archived])
    ])
    func entry(_ id: WorktreeID) -> NavigationHistory.Entry {
      NavigationHistory.Entry(projectID: projectID, worktreeID: id)
    }

    let history = NavigationHistory(
      back: [entry(live.id), entry(deleted), entry(archived.id)],
      forward: [entry(deleted), entry(live.id)]
    )
    let pruned = history.pruned(to: catalog)
    #expect(pruned.back == [entry(live.id), entry(archived.id)])
    #expect(pruned.forward == [entry(live.id)])
  }
}
