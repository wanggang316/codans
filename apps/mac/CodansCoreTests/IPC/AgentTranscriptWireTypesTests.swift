import CodansCore
import Foundation
import Testing

@testable import CodansIPC

struct AgentTranscriptWireTypesTests {
  static let items = [
    AgentTranscriptItem(id: "u1#0", kind: .user, text: "Fix it", timestamp: "2026-12-04T10:00:00Z"),
    AgentTranscriptItem(id: "a1#0", kind: .toolCall, toolUseID: "toolu_1", toolName: "Bash", toolSummary: "ls"),
    AgentTranscriptItem(id: "u2#0", kind: .toolResult, text: "ok", toolUseID: "toolu_1", isError: true),
  ]

  private func roundTrip(_ frame: IPC.AgentTranscriptFrame) throws -> IPC.AgentTranscriptFrame {
    try JSONDecoder().decode(IPC.AgentTranscriptFrame.self, from: JSONEncoder().encode(frame))
  }

  @Test(arguments: [
    IPC.AgentTranscriptPayload.reset(
      IPC.AgentTranscriptSnapshot(
        state: .ready, agent: "claude-code", sessionID: "s-1", items: AgentTranscriptWireTypesTests.items,
        olderCursor: 4096)),
    .reset(IPC.AgentTranscriptSnapshot(state: .waiting, agent: "claude-code", sessionID: "s-1")),
    .reset(IPC.AgentTranscriptSnapshot(state: .unavailable, reason: "noAgent")),
    .append(AgentTranscriptWireTypesTests.items),
    .heartbeat,
  ])
  func everyKindRoundTrips(payload: IPC.AgentTranscriptPayload) throws {
    let frame = IPC.AgentTranscriptFrame(seq: 4, payload: payload)
    #expect(try roundTrip(frame) == frame)
  }

  @Test
  func frameIsFlatAndLeavesOutWhatIsAbsent() throws {
    let frame = IPC.AgentTranscriptFrame(seq: 2, payload: .append([Self.items[0]]))
    let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(frame)) as? [String: Any])
    #expect(object["kind"] as? String == "append")
    #expect(object["seq"] as? Int == 2)
    #expect(object["v"] as? Int == 1)
    let item = try #require((object["items"] as? [[String: Any]])?.first)
    #expect(Set(item.keys) == ["id", "kind", "text", "timestamp"])
  }

  @Test
  func unknownKindsAndStatesFromANewerMacDecode() throws {
    let frame = try JSONDecoder().decode(
      IPC.AgentTranscriptFrame.self, from: Data(#"{"seq":9,"kind":"typing","text":"…"}"#.utf8))
    #expect(frame.payload == .unknown(kind: "typing"))
    #expect(frame.v == 1)

    let snapshot = try JSONDecoder().decode(
      IPC.AgentTranscriptSnapshot.self,
      from: Data(#"{"state":"paused","items":[{"id":"x#0","kind":"plan","text":"1. do"}]}"#.utf8))
    #expect(snapshot.state == .unavailable)
    #expect(snapshot.items.first?.knownKind == nil)
  }
}
