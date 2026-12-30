import CodansIPC
import Foundation

extension IPC.TerminalTheme {
  /// The wire form of the colours libghostty resolved, or nil unless the
  /// background, the foreground and all 16 ANSI colours are known: a
  /// mirror given part of a theme would mix it with its own.
  nonisolated init?(_ colors: GhosttyThemePreview) {
    func hex(_ rgb: GhosttyThemePreview.RGB) -> String {
      func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
      return Self.hex(r: byte(rgb.r), g: byte(rgb.g), b: byte(rgb.b))
    }
    guard let background = colors.background, let foreground = colors.foreground else { return nil }
    let palette = (0..<Self.paletteCount).compactMap { colors.palette[$0] }
    guard palette.count == Self.paletteCount else { return nil }
    self.init(
      background: hex(background), foreground: hex(foreground), cursor: colors.cursor.map(hex),
      palette: palette.map(hex))
  }
}
