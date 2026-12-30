import CodansIPC
import SwiftTerm
import SwiftUI
import UIKit

/// The colours a mirrored terminal is drawn with: the Mac's, as its
/// stream last sent them, so a pane looks the same on both screens.
nonisolated struct TerminalTheme: Equatable, Sendable {
  nonisolated struct RGB: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8

    init(r: UInt8, g: UInt8, b: UInt8) {
      self.r = r
      self.g = g
      self.b = b
    }

    init(_ hex: UInt32) {
      self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF))
    }

    init?(wire: String) {
      guard let parts = IPC.TerminalTheme.components(wire) else { return nil }
      self.init(r: parts.r, g: parts.g, b: parts.b)
    }

    var uiColor: UIColor {
      UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    var color: SwiftUI.Color { SwiftUI.Color(uiColor: uiColor) }

    /// SwiftTerm colour components are 16-bit.
    var terminalColor: SwiftTerm.Color {
      SwiftTerm.Color(red: UInt16(r) * 257, green: UInt16(g) * 257, blue: UInt16(b) * 257)
    }

    /// Perceived brightness, 0 (black) to 1 (white).
    var luminance: Double {
      (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255
    }

    /// This colour moved `fraction` of the way to `other`.
    func mixed(with other: RGB, _ fraction: Double) -> RGB {
      func mix(_ from: UInt8, _ to: UInt8) -> UInt8 {
        UInt8((Double(from) + (Double(to) - Double(from)) * fraction).rounded())
      }
      return RGB(r: mix(r, other.r), g: mix(g, other.g), b: mix(b, other.b))
    }
  }

  let background: RGB
  let foreground: RGB
  /// Nil when the Mac's cursor follows the cell: drawn in the foreground.
  let cursor: RGB?
  /// The 16 ANSI colours.
  let palette: [RGB]

  /// Used until a Mac has sent its colours: a dark terminal, which is
  /// what agent TUIs most often pick their colours for.
  static let fallback = TerminalTheme(
    background: RGB(0x131416),
    foreground: RGB(0xE0E0E0),
    cursor: RGB(0xEBEBEB),
    palette: fallbackPalette.map { RGB($0) })

  private static let fallbackPalette: [UInt32] = [
    0x1D1F21, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xC8CCD4,
    0x5C6370, 0xFF7A85, 0xB5E08F, 0xFFD68A, 0x80C4FF, 0xDA9BEE, 0x7AD3DE, 0xF2F4F8,
  ]

  init(background: RGB, foreground: RGB, cursor: RGB?, palette: [RGB]) {
    self.background = background
    self.foreground = foreground
    self.cursor = cursor
    self.palette = palette
  }

  /// Nil for a theme that is not whole (see `IPC.TerminalTheme.isValid`):
  /// drawing part of one would mix the Mac's colours with this device's.
  init?(_ wire: IPC.TerminalTheme) {
    guard wire.isValid, let background = RGB(wire: wire.background), let foreground = RGB(wire: wire.foreground)
    else { return nil }
    let palette = wire.palette.compactMap { RGB(wire: $0) }
    guard palette.count == IPC.TerminalTheme.paletteCount else { return nil }
    self.init(
      background: background, foreground: foreground, cursor: wire.cursor.flatMap { RGB(wire: $0) },
      palette: palette)
  }

  var isDark: Bool { background.luminance < 0.5 }

  /// The room between split panes: the background, set back a little.
  var gap: RGB { background.mixed(with: RGB(0x000000), isDark ? 0.5 : 0.14) }
}

/// The theme every terminal on this device is drawn with. One for the
/// app, as on the Mac, where all panes share the terminal settings; the
/// last one a Mac sent is kept across launches, so a terminal opens in
/// the Mac's colours before its stream has said anything.
@MainActor
@Observable
final class TerminalThemeStore {
  static let shared = TerminalThemeStore()

  /// Posted after `theme` changed, for the UIKit views, which cannot
  /// observe it.
  static let didChange = Notification.Name("TerminalThemeStore.didChange")

  private(set) var theme: TerminalTheme

  @ObservationIgnored private let defaults: UserDefaults
  private static let key = "terminal.theme"

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    theme =
      defaults.data(forKey: Self.key)
      .flatMap { try? JSONDecoder().decode(IPC.TerminalTheme.self, from: $0) }
      .flatMap { TerminalTheme($0) } ?? .fallback
  }

  // Explicit: a synthesized isolated deinit on an observable has crashed
  // on release.
  deinit {}

  /// Takes the colours a Mac's stream sent. One that is not whole is
  /// ignored and the current theme stays.
  func adopt(_ wire: IPC.TerminalTheme) {
    guard let adopted = TerminalTheme(wire), adopted != theme else { return }
    theme = adopted
    if let data = try? JSONEncoder().encode(wire) { defaults.set(data, forKey: Self.key) }
    NotificationCenter.default.post(name: Self.didChange, object: self)
  }
}
