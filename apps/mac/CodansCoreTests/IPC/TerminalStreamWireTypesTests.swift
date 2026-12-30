import CodansCore
import Foundation
import Testing

@testable import CodansIPC

struct TerminalStreamWireTypesTests {
  private func roundTrip(_ frame: IPC.TerminalStreamFrame) throws -> IPC.TerminalStreamFrame {
    try JSONDecoder().decode(IPC.TerminalStreamFrame.self, from: JSONEncoder().encode(frame))
  }

  private func json(_ frame: IPC.TerminalStreamFrame) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(frame))
    return try #require(object as? [String: Any])
  }

  @Test(arguments: [
    IPC.TerminalStreamPayload.reset(cols: 120, rows: 40, fidelity: .exact),
    .reset(cols: 80, rows: 24, fidelity: .approximate),
    .output(Data([0x1B, 0x5B, 0x48, 0x00, 0xFF])),
    .resized(cols: 100, rows: 30),
    .theme(
      IPC.TerminalTheme(
        background: "#FFFFFF", foreground: "#1D1F21", cursor: "#FF0000",
        palette: Array(repeating: "#123456", count: 16))),
    .theme(
      IPC.TerminalTheme(background: "#000000", foreground: "#EEEEEE", palette: Array(repeating: "#ABCDEF", count: 16))),
    .heartbeat,
    .exited(reason: "sessionEnded", exitCode: nil),
    .exited(reason: "sessionEnded", exitCode: 2),
  ])
  func everyKindRoundTrips(payload: IPC.TerminalStreamPayload) throws {
    let frame = IPC.TerminalStreamFrame(seq: 7, epoch: 2, payload: payload)
    #expect(try roundTrip(frame) == frame)
  }

  @Test
  func frameIsFlatWithBase64Output() throws {
    let frame = IPC.TerminalStreamFrame(seq: 3, epoch: 1, payload: .output(Data("hi".utf8)))
    let object = try json(frame)
    #expect(object["v"] as? Int == 1)
    #expect(object["seq"] as? Int == 3)
    #expect(object["epoch"] as? Int == 1)
    #expect(object["kind"] as? String == "output")
    #expect(object["data"] as? String == "aGk=")
  }

  @Test
  func resetCarriesSizeAndFidelity() throws {
    let object = try json(
      IPC.TerminalStreamFrame(seq: 1, epoch: 1, payload: .reset(cols: 90, rows: 30, fidelity: .approximate)))
    #expect(object["kind"] as? String == "reset")
    #expect(object["cols"] as? Int == 90)
    #expect(object["rows"] as? Int == 30)
    #expect(object["fidelity"] as? String == "approximate")
  }

  @Test
  func themeNestsItsColours() throws {
    let theme = IPC.TerminalTheme(
      background: "#FDF6E3", foreground: "#657B83", palette: Array(repeating: "#073642", count: 16))
    let object = try json(IPC.TerminalStreamFrame(seq: 1, epoch: 1, payload: .theme(theme)))
    #expect(object["kind"] as? String == "theme")
    let colours = try #require(object["theme"] as? [String: Any])
    #expect(colours["background"] as? String == "#FDF6E3")
    #expect(colours["foreground"] as? String == "#657B83")
    #expect(colours["cursor"] == nil)
    #expect((colours["palette"] as? [String])?.count == 16)
  }

  @Test
  func themeValidityNeedsSixteenParsableColours() {
    let palette = Array(repeating: "#073642", count: 16)
    #expect(IPC.TerminalTheme(background: "#FDF6E3", foreground: "#657B83", palette: palette).isValid)
    let short = Array(palette.dropLast())
    #expect(!IPC.TerminalTheme(background: "#FDF6E3", foreground: "#657B83", palette: short).isValid)
    #expect(!IPC.TerminalTheme(background: "FDF6E3", foreground: "#657B83", palette: palette).isValid)
    #expect(!IPC.TerminalTheme(background: "#FDF6E3", foreground: "#65GB83", palette: palette).isValid)
    #expect(!IPC.TerminalTheme(background: "#FDF6E3", foreground: "#657B83", cursor: "red", palette: palette).isValid)
    #expect(IPC.TerminalTheme.hex(r: 253, g: 246, b: 227) == "#FDF6E3")
    #expect(IPC.TerminalTheme.components("#FDF6E3").map { [$0.r, $0.g, $0.b] } == [253, 246, 227])
  }

  @Test
  func unknownKindDecodesAsUnknown() throws {
    let data = Data(#"{"v":1,"seq":9,"epoch":1,"kind":"bell","volume":3}"#.utf8)
    let frame = try JSONDecoder().decode(IPC.TerminalStreamFrame.self, from: data)
    #expect(frame.payload == .unknown(kind: "bell"))
    #expect(frame.seq == 9)
  }

  @Test
  func unknownFidelityIsApproximate() throws {
    let data = Data(#"{"v":1,"seq":1,"epoch":1,"kind":"reset","cols":80,"rows":24,"fidelity":"lossy"}"#.utf8)
    let frame = try JSONDecoder().decode(IPC.TerminalStreamFrame.self, from: data)
    #expect(frame.payload == .reset(cols: 80, rows: 24, fidelity: .approximate))
  }

  @Test
  func outputThatIsNotBase64IsRejected() {
    let data = Data(#"{"v":1,"seq":1,"epoch":1,"kind":"output","data":"***"}"#.utf8)
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(IPC.TerminalStreamFrame.self, from: data)
    }
  }

  @Test
  func attachRequestOptionalFieldsAreOmittable() throws {
    let paneID = PaneID()
    let data = Data(#"{"paneID":{"raw":"\#(paneID.raw.uuidString)"}}"#.utf8)
    let request = try JSONDecoder().decode(IPC.PaneAttachStreamRequest.self, from: data)
    #expect(request == IPC.PaneAttachStreamRequest(paneID: paneID))

    let full = IPC.PaneAttachStreamRequest(paneID: paneID, scrollbackRows: 200, coalesceMillis: 30)
    #expect(
      try JSONDecoder().decode(IPC.PaneAttachStreamRequest.self, from: JSONEncoder().encode(full)) == full)
  }

  @Test
  func requestHeadNamesAnUnknownMethod() throws {
    let data = Data(#"{"id":"r1","method":"pane.teleport","params":{}}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(IPC.Request.self, from: data) }
    let head = try JSONDecoder().decode(IPC.RequestHead.self, from: data)
    #expect(head == IPC.RequestHead(id: "r1", method: "pane.teleport"))
    #expect(head.unknownMethodError == .unknownMethod("pane.teleport"))
  }

  @Test
  func requestHeadOfAKnownMethodIsNotUnknown() throws {
    let head = try JSONDecoder().decode(
      IPC.RequestHead.self, from: Data(#"{"id":"r2","method":"system.ping","params":7}"#.utf8))
    #expect(head.unknownMethodError == nil)
    let noMethod = try JSONDecoder().decode(IPC.RequestHead.self, from: Data(#"{"id":"r3","method":5}"#.utf8))
    #expect(noMethod.method == nil)
    #expect(noMethod.unknownMethodError == nil)
  }
}
