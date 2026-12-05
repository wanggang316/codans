import Foundation
import Testing

@testable import CodansCore

struct ClaudeSessionLocatorTests {
  private static let sessionA = "11111111-1111-4111-8111-111111111111"
  private static let sessionB = "22222222-2222-4222-8222-222222222222"

  /// A throwaway home with `.claude/sessions` and `.claude/projects`.
  private func makeHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("claude-home-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: home.appendingPathComponent(".claude/sessions"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
    return home
  }

  private func writeSession(_ home: URL, pid: Int32, sessionID: String, cwd: String) throws {
    let json = #"{"pid":\#(pid),"sessionId":"\#(sessionID)","cwd":"\#(cwd)","kind":"interactive"}"#
    try Data(json.utf8).write(to: home.appendingPathComponent(".claude/sessions/\(pid).json"))
    // Claude Code keeps a key beside each session file.
    try Data().write(to: home.appendingPathComponent(".claude/sessions/\(pid).abc.key"))
  }

  @discardableResult
  private func writeTranscript(_ home: URL, cwd: String, sessionID: String, modified: Date = Date()) throws -> URL {
    let directory = home.appendingPathComponent(".claude/projects")
      .appendingPathComponent(ClaudeSessionLocator.projectDirName(for: cwd))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(sessionID).jsonl")
    try Data("{}\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    return url
  }

  @Test
  func projectDirNameMungesEveryNonAlphanumeric() {
    #expect(ClaudeSessionLocator.projectDirName(for: "/Users/a/.b/c_d") == "-Users-a--b-c-d")
  }

  @Test
  func locatesTheSessionOfTheForegroundProcess() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeSession(home, pid: 100, sessionID: Self.sessionA, cwd: "/work/repo")
    try writeSession(home, pid: 200, sessionID: Self.sessionB, cwd: "/work/repo")
    try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionA)
    let expected = try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionB)

    let located = ClaudeSessionLocator.locate(processIDs: [7, 200], cwd: "/work/repo", home: home)
    #expect(located?.sessionID == Self.sessionB)
    #expect(located?.transcript?.path == expected.path)
  }

  @Test
  func aSessionWithoutARecordYetIsLocatedWithoutOne() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeSession(home, pid: 100, sessionID: Self.sessionA, cwd: "/work/repo")
    // An older session of the same directory must not stand in for it.
    try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionB)

    let located = ClaudeSessionLocator.locate(processIDs: [100], cwd: "/work/repo", home: home)
    #expect(located == ClaudeSessionLocator.Located(sessionID: Self.sessionA, transcript: nil))
  }

  @Test
  func recordInAnotherProjectDirectoryIsFoundByID() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeSession(home, pid: 100, sessionID: Self.sessionA, cwd: "/work/repo/sub")
    let expected = try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionA)

    let located = ClaudeSessionLocator.locate(processIDs: [100], cwd: "/work/repo", home: home)
    #expect(located?.transcript?.path == expected.path)
  }

  @Test
  func withoutProcessesTheOnlyLiveSessionOfTheDirectoryIsUsed() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeSession(home, pid: 100, sessionID: Self.sessionA, cwd: "/work/repo/")
    try writeSession(home, pid: 200, sessionID: Self.sessionB, cwd: "/work/other")
    try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionA)

    #expect(ClaudeSessionLocator.locate(processIDs: [], cwd: "/work/repo", home: home)?.sessionID == Self.sessionA)
  }

  @Test
  func withoutSessionFilesTheNewestRecordOfTheDirectoryIsUsed() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionA, modified: Date(timeIntervalSinceNow: -600))
    try writeTranscript(home, cwd: "/work/repo", sessionID: Self.sessionB, modified: Date(timeIntervalSinceNow: -60))

    #expect(ClaudeSessionLocator.locate(processIDs: [100], cwd: "/work/repo", home: home)?.sessionID == Self.sessionB)
    #expect(ClaudeSessionLocator.locate(processIDs: [], cwd: "/work/empty", home: home) == nil)
  }

  @Test
  func sessionIDsThatAreNotFileNamesAreRefused() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    #expect(ClaudeSessionLocator.transcript(sessionID: "../../etc/passwd", cwd: "/work/repo", home: home) == nil)
  }
}
