import Foundation
import Testing

@testable import Codans
@testable import CodansIPC

/// The Mac's resolved terminal colours on the wire: whole or not at all.
struct TerminalThemeWireTests {
  private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> GhosttyThemePreview.RGB {
    GhosttyThemePreview.RGB(r: r, g: g, b: b)
  }

  private static func palette(count: Int) -> [Int: GhosttyThemePreview.RGB] {
    Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, rgb(Double($0) / 255, 0, 0)) })
  }

  @Test
  func resolvedColoursBecomeHex() throws {
    let colors = GhosttyThemePreview(
      background: Self.rgb(1, 1, 1), foreground: Self.rgb(0, 0.5, 1), cursor: nil, palette: Self.palette(count: 16))
    let theme = try #require(IPC.TerminalTheme(colors))
    #expect(theme.background == "#FFFFFF")
    #expect(theme.foreground == "#0080FF")
    #expect(theme.cursor == nil)
    #expect(theme.palette.first == "#000000")
    #expect(theme.palette.last == "#0F0000")
    #expect(theme.isValid)
  }

  @Test
  func partOfAThemeIsNotSent() {
    let palette = Self.palette(count: 16)
    #expect(
      IPC.TerminalTheme(
        GhosttyThemePreview(background: nil, foreground: Self.rgb(0, 0, 0), cursor: nil, palette: palette)) == nil)
    #expect(
      IPC.TerminalTheme(
        GhosttyThemePreview(
          background: Self.rgb(1, 1, 1), foreground: Self.rgb(0, 0, 0), cursor: nil, palette: Self.palette(count: 15)))
        == nil)
    #expect(IPC.TerminalTheme(.empty) == nil)
  }
}
