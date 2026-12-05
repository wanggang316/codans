import Foundation
import Testing

@testable import CodansCore

struct ClaudeTranscriptDecoderTests {
  private func items(_ json: String) -> [AgentTranscriptItem] {
    ClaudeTranscriptDecoder.items(fromLine: Data(json.utf8))
  }

  // MARK: - User

  @Test
  func typedPromptIsOneUserItem() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","timestamp":"2026-12-04T10:00:00Z","message":{"role":"user","content":"Fix the tests"}}"#
    )
    #expect(
      decoded == [
        AgentTranscriptItem(id: "u1#0", kind: .user, text: "Fix the tests", timestamp: "2026-12-04T10:00:00Z")
      ])
  }

  @Test
  func promptBlocksJoinAndImagesLeaveAMark() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"what is this"}]}}"#
    )
    #expect(decoded.map(\.text) == ["[image]\nwhat is this"])
    #expect(decoded.map(\.kind) == ["user"])
  }

  @Test
  func injectedAndWrapperTurnsAreDropped() {
    let lines = [
      #"{"type":"user","uuid":"u1","isMeta":true,"message":{"role":"user","content":"Caveat: whatever"}}"#,
      #"{"type":"user","uuid":"u2","isCompactSummary":true,"message":{"role":"user","content":"Summary"}}"#,
      #"{"type":"user","uuid":"u3","isSidechain":true,"message":{"role":"user","content":"subagent prompt"}}"#,
      #"{"type":"user","uuid":"u4","message":{"role":"user","content":"<local-command-stdout>ok</local-command-stdout>"}}"#,
      #"{"type":"user","uuid":"u5","message":{"role":"user","content":"<system-reminder>hi</system-reminder>"}}"#,
    ]
    for line in lines { #expect(items(line).isEmpty) }
  }

  @Test
  func promptStartingWithMarkupIsKept() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"<div>why is this broken</div>"}}"#)
    #expect(decoded.map(\.text) == ["<div>why is this broken</div>"])
  }

  @Test
  func slashCommandShowsAsTyped() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"<command-name>/compact</command-name>\n<command-message>compact</command-message>\n<command-args>keep the plan</command-args>"}}"#
    )
    #expect(decoded.map(\.text) == ["/compact keep the plan"])
  }

  @Test
  func interruptionIsANotice() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#
    )
    #expect(decoded.map(\.kind) == ["notice"])
    #expect(decoded.map(\.text) == ["Interrupted"])
  }

  // MARK: - Assistant

  @Test
  func assistantTextAndToolUseKeepBlockOrder() {
    let decoded = items(
      #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","content":[{"type":"thinking","thinking":"","signature":"x"},{"type":"text","text":"Running it."},{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls -la\necho done","description":"List"}}]}}"#
    )
    #expect(decoded.map(\.id) == ["a1#1", "a1#2"])
    #expect(decoded.map(\.kind) == ["assistant", "toolCall"])
    #expect(decoded[0].text == "Running it.")
    #expect(decoded[1].toolName == "Bash")
    #expect(decoded[1].toolUseID == "toolu_1")
    #expect(decoded[1].toolSummary == "ls -la")
  }

  @Test
  func emptyAssistantTextIsDropped() {
    #expect(items(#"{"type":"assistant","uuid":"a1","message":{"content":[{"type":"text","text":"\n\n"}]}}"#).isEmpty)
  }

  @Test
  func toolSummaryNamesTheFileOrPattern() {
    #expect(ClaudeTranscriptDecoder.toolSummary(input: ["file_path": "/a/b.swift", "old_string": "x"]) == "/a/b.swift")
    #expect(ClaudeTranscriptDecoder.toolSummary(input: ["pattern": "TODO", "path": "/a"]) == "TODO")
    #expect(ClaudeTranscriptDecoder.toolSummary(input: ["todos": [1]]) == nil)
  }

  // MARK: - Tool results

  @Test
  func toolResultCarriesItsCallAndError() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","is_error":true,"content":[{"type":"text","text":"exit 1"}]}]},"toolUseResult":"Error: exit 1"}"#
    )
    #expect(decoded.count == 1)
    #expect(decoded[0].kind == "toolResult")
    #expect(decoded[0].toolUseID == "toolu_1")
    #expect(decoded[0].text == "exit 1")
    #expect(decoded[0].isError == true)
    #expect(decoded[0].diff == nil)
  }

  @Test
  func longToolOutputIsCut() {
    let output = String(repeating: "x", count: ClaudeTranscriptDecoder.maxToolOutputCharacters + 10)
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":""# + output
        + #""}]}}"#)
    #expect(decoded[0].text?.count == ClaudeTranscriptDecoder.maxToolOutputCharacters)
    #expect(decoded[0].isTruncated == true)
  }

  @Test
  func editResultCarriesAUnifiedDiff() {
    let decoded = items(
      #"{"type":"user","uuid":"u1","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":"updated"}]},"toolUseResult":{"filePath":"/a/b.swift","structuredPatch":[{"oldStart":3,"oldLines":2,"newStart":3,"newLines":2,"lines":[" keep","-old","+new"]}]}}"#
    )
    #expect(decoded[0].diff == "@@ -3,2 +3,2 @@\n keep\n-old\n+new")
  }

  // MARK: - Everything else

  @Test
  func nonConversationLinesYieldNothing() {
    let lines = [
      #"{"type":"attachment","uuid":"x","attachment":{}}"#,
      #"{"type":"system","subtype":"turn_duration","uuid":"s"}"#,
      #"{"type":"file-history-snapshot"}"#,
      "not json",
      "",
      "[1,2]",
    ]
    for line in lines { #expect(items(line).isEmpty) }
  }
}
