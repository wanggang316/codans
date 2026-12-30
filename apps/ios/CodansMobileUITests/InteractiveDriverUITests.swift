import XCTest

/// A command loop for exploring the app by hand from a shell: each
/// `<n>.cmd` file in `CODANS_DRIVE_DIR` holds one command, and its result
/// lands in `<n>.out`. Skipped unless `CODANS_DRIVE_DIR` is set, so a plain
/// `make test` never runs it.
///
/// Commands (arguments are `key=value`, the last one takes the rest of the line):
///   launch [env=K=V,K=V]     open url=<url>         terminate | activate | home
///   tap id=<id> | label=<l> | at=<x>,<y>            (x, y in 0…1 of the screen)
///   double at=<x>,<y>        press at=<x>,<y> for=<s> | id=<id> for=<s>
///   swipe from=<x>,<y> to=<x>,<y> [for=<s>]         pinch scale=<s>
///   type text=<text>         (`\n` is Return)
///   sb label=<l>             tap a SpringBoard button
///   shot name=<name>         tree                   rotate to=<portrait|left|right>
///   wait id=<id> [for=<s>]   sleep for=<s>          quit
final class InteractiveDriverUITests: XCTestCase {
  private var dir: URL!
  private var app: XCUIApplication!

  @MainActor
  func testDrive() throws {
    guard let path = ProcessInfo.processInfo.environment["CODANS_DRIVE_DIR"], !path.isEmpty else {
      throw XCTSkip("CODANS_DRIVE_DIR is not set")
    }
    dir = URL(fileURLWithPath: path)
    app = XCUIApplication()
    continueAfterFailure = true
    var next = 1
    let deadline = Date().addingTimeInterval(6 * 3600)
    FileManager.default.createFile(atPath: dir.appendingPathComponent("ready").path, contents: nil)
    while Date() < deadline {
      let file = dir.appendingPathComponent("\(next).cmd")
      guard let line = try? String(contentsOf: file, encoding: .utf8) else {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        continue
      }
      let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
      let result = run(command)
      try? result.write(to: dir.appendingPathComponent("\(next).out"), atomically: true, encoding: .utf8)
      next += 1
      if command == "quit" { return }
    }
  }

  @MainActor
  private func run(_ command: String) -> String {
    let verb = command.split(separator: " ").first.map(String.init) ?? ""
    let args = arguments(String(command.dropFirst(verb.count)))
    let screen = app.windows.firstMatch
    func point(_ value: String?) -> XCUICoordinate? {
      guard let parts = value?.split(separator: ",").compactMap({ Double($0) }), parts.count == 2 else { return nil }
      return screen.coordinate(withNormalizedOffset: CGVector(dx: parts[0], dy: parts[1]))
    }
    func element() -> XCUIElement? {
      if let id = args["id"] { return app.descendants(matching: .any)[id].firstMatch }
      if let label = args["label"] {
        return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
      }
      return nil
    }
    let seconds = args["for"].flatMap(Double.init)
    switch verb {
    case "launch":
      for pair in (args["env"] ?? "").split(separator: ",") {
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { app.launchEnvironment[kv[0]] = kv[1] }
      }
      app.launch()
    case "open":
      guard let url = args["url"].flatMap(URL.init(string:)) else { return "bad url" }
      app.open(url)
    case "terminate": app.terminate()
    case "activate": app.activate()
    case "home": XCUIDevice.shared.press(.home)
    case "tap":
      if let target = point(args["at"]) {
        target.tap()
      } else if let target = element() {
        guard target.waitForExistence(timeout: seconds ?? 5) else { return "not found" }
        target.tap()
      } else {
        return "no target"
      }
    case "double":
      guard let target = point(args["at"]) else { return "no target" }
      target.doubleTap()
    case "press":
      if let target = point(args["at"]) {
        target.press(forDuration: seconds ?? 1)
      } else if let target = element(), target.waitForExistence(timeout: 5) {
        target.press(forDuration: seconds ?? 1)
      } else {
        return "not found"
      }
    case "swipe":
      guard let from = point(args["from"]), let to = point(args["to"]) else { return "no target" }
      from.press(forDuration: seconds ?? 0.05, thenDragTo: to)
    case "pinch":
      screen.pinch(withScale: args["scale"].flatMap(Double.init) ?? 1.5, velocity: 1)
    case "type":
      // Typing with no keyboard up fails the test, which would end the loop.
      guard app.keyboards.firstMatch.waitForExistence(timeout: seconds ?? 3) else { return "no keyboard" }
      app.typeText((args["text"] ?? "").replacingOccurrences(of: "\\n", with: "\n"))
    case "sb":
      let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let button = springboard.buttons[args["label"] ?? ""].firstMatch
      guard button.waitForExistence(timeout: seconds ?? 5) else { return "not found" }
      button.tap()
    case "shot":
      let png = XCUIScreen.main.screenshot().pngRepresentation
      let url = dir.appendingPathComponent("\(args["name"] ?? "shot").png")
      try? png.write(to: url)
      return url.path
    case "tree": return app.debugDescription
    case "rotate":
      let orientations: [String: UIDeviceOrientation] = [
        "portrait": .portrait, "left": .landscapeLeft, "right": .landscapeRight,
      ]
      XCUIDevice.shared.orientation = orientations[args["to"] ?? ""] ?? .portrait
    case "wait":
      guard let target = element() else { return "no target" }
      return target.waitForExistence(timeout: seconds ?? 10) ? "ok" : "not found"
    case "sleep": RunLoop.current.run(until: Date().addingTimeInterval(seconds ?? 1))
    case "quit": break
    default: return "unknown command"
    }
    return "ok"
  }

  /// `key=value` pairs; the last key takes the rest of the line, so text may
  /// hold spaces.
  private func arguments(_ text: String) -> [String: String] {
    var result: [String: String] = [:]
    let keys = ["id", "label", "at", "from", "to", "for", "scale", "name", "env", "url", "text"]
    var rest = Substring(text.trimmingCharacters(in: .whitespaces))
    while let equals = rest.firstIndex(of: "=") {
      let key = String(rest[..<equals])
      guard keys.contains(key) else { break }
      let after = rest[rest.index(after: equals)...]
      if key == "text" || key == "label" || key == "url" {
        result[key] = String(after)
        break
      }
      let end = after.firstIndex(of: " ") ?? after.endIndex
      result[key] = String(after[..<end])
      rest = after[end...].drop { $0 == " " }
    }
    return result
  }
}
