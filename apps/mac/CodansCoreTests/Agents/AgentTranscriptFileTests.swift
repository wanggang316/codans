import Foundation
import Testing

@testable import CodansCore

struct AgentTranscriptFileTests {
  /// One item per line whose text is the line itself; `skip` lines yield
  /// nothing, like the record's non-conversation lines.
  private static let decode: AgentTranscriptFile.LineDecoder = { data in
    guard let text = String(bytes: data, encoding: .utf8) else { return [] }
    guard !text.hasPrefix("skip") else { return [] }
    return [AgentTranscriptItem(id: text, kind: .user, text: text)]
  }

  private func makeFile(_ contents: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-\(UUID().uuidString).jsonl")
    try Data(contents.utf8).write(to: url)
    return url
  }

  @Test
  func tailReturnsTheNewestLinesAndWhereTheyStart() throws {
    let url = try makeFile("one\ntwo\nthree\nfour\n")
    defer { try? FileManager.default.removeItem(at: url) }
    let page = try #require(AgentTranscriptFile.readTail(at: url, minItems: 2, decode: Self.decode))
    #expect(page.items.map(\.id) == ["three", "four"])
    #expect(page.startOffset == 8)
    #expect(page.endOffset == 19)
    #expect(page.hasOlder)
  }

  @Test
  func olderPageContinuesBeforeTheCursor() throws {
    let url = try makeFile("one\ntwo\nthree\nfour\n")
    defer { try? FileManager.default.removeItem(at: url) }
    let page = try #require(AgentTranscriptFile.readTail(at: url, before: 8, minItems: 5, decode: Self.decode))
    #expect(page.items.map(\.id) == ["one", "two"])
    #expect(page.startOffset == 0)
    #expect(!page.hasOlder)
  }

  @Test
  func tailSkipsLinesWithoutItemsAndTheUnfinishedLastLine() throws {
    let url = try makeFile("one\nskip a\nskip b\ntwo\nthr")
    defer { try? FileManager.default.removeItem(at: url) }
    let page = try #require(AgentTranscriptFile.readTail(at: url, minItems: 2, decode: Self.decode))
    #expect(page.items.map(\.id) == ["one", "two"])
    #expect(page.startOffset == 0)
    #expect(page.endOffset == 22)
  }

  @Test
  func tailGrowsItsWindowOverLongLines() throws {
    let long = String(repeating: "x", count: Int(AgentTranscriptFile.initialWindow) + 100)
    let url = try makeFile("one\nskip\(long)\ntwo\n")
    defer { try? FileManager.default.removeItem(at: url) }
    let page = try #require(AgentTranscriptFile.readTail(at: url, minItems: 2, decode: Self.decode))
    #expect(page.items.map(\.id) == ["one", "two"])
    #expect(page.startOffset == 0)
  }

  @Test
  func emptyAndMissingFiles() throws {
    let url = try makeFile("")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(
      AgentTranscriptFile.readTail(at: url, minItems: 2, decode: Self.decode)
        == AgentTranscriptFile.Page(items: [], startOffset: 0, endOffset: 0))
    let missing = url.deletingLastPathComponent().appendingPathComponent("missing-\(UUID().uuidString)")
    #expect(AgentTranscriptFile.readTail(at: missing, minItems: 2, decode: Self.decode) == nil)
    #expect(AgentTranscriptFile.readForward(at: missing, from: 0, decode: Self.decode) == nil)
  }

  @Test
  func forwardReadsOnlyCompleteNewLines() throws {
    let url = try makeFile("one\ntwo\n")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(
      AgentTranscriptFile.readForward(at: url, from: 8, decode: Self.decode)
        == AgentTranscriptFile.Page(items: [], startOffset: 8, endOffset: 8))

    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("three\nfo".utf8))
    try handle.close()
    let page = try #require(AgentTranscriptFile.readForward(at: url, from: 8, decode: Self.decode))
    #expect(page.items.map(\.id) == ["three"])
    #expect(page.endOffset == 14)
  }

  @Test
  func forwardRefusesAFileShorterThanTheOffset() throws {
    let url = try makeFile("one\n")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(AgentTranscriptFile.readForward(at: url, from: 40, decode: Self.decode) == nil)
  }
}
