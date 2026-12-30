import CodansIPC
import Foundation
import Testing

@testable import CodansMobile

/// The Mac's terminal colours on the phone: taken whole or not at all,
/// and remembered across launches.
@MainActor
struct TerminalThemeTests {
  private static let light = IPC.TerminalTheme(
    background: "#FDF6E3", foreground: "#657B83", cursor: "#DC322F",
    palette: (0..<16).map { IPC.TerminalTheme.hex(r: UInt8($0 * 16), g: 0x36, b: 0x42) })

  private func makeDefaults() throws -> UserDefaults {
    let name = "terminal-theme-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test
  func wireThemeBecomesColours() throws {
    let theme = try #require(TerminalTheme(Self.light))
    #expect(theme.background == TerminalTheme.RGB(0xFDF6E3))
    #expect(theme.foreground == TerminalTheme.RGB(0x657B83))
    #expect(theme.cursor == TerminalTheme.RGB(0xDC322F))
    #expect(theme.palette.count == 16)
    #expect(theme.palette[2] == TerminalTheme.RGB(r: 32, g: 0x36, b: 0x42))
    #expect(!theme.isDark)
    #expect(TerminalTheme.fallback.isDark)
  }

  @Test
  func incompleteThemeIsRefused() {
    let short = IPC.TerminalTheme(background: "#FDF6E3", foreground: "#657B83", palette: ["#000000"])
    #expect(TerminalTheme(short) == nil)
    let unparsable = IPC.TerminalTheme(
      background: "cream", foreground: "#657B83", palette: Array(repeating: "#000000", count: 16))
    #expect(TerminalTheme(unparsable) == nil)
  }

  @Test
  func storeStartsOnTheFallbackAndRemembersTheMacsTheme() throws {
    let defaults = try makeDefaults()
    let store = TerminalThemeStore(defaults: defaults)
    #expect(store.theme == .fallback)

    store.adopt(Self.light)
    #expect(store.theme == TerminalTheme(Self.light))
    // An unusable theme leaves the current one in place.
    store.adopt(IPC.TerminalTheme(background: "#000000", foreground: "#FFFFFF", palette: []))
    #expect(store.theme == TerminalTheme(Self.light))

    #expect(TerminalThemeStore(defaults: defaults).theme == TerminalTheme(Self.light))
  }
}
