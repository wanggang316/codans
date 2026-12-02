import MetalKit
import SwiftTerm
import UIKit

/// A render-only SwiftTerm view whose grid is the Mac pane's, never one
/// derived from the view's size.
///
/// SwiftTerm computes its grid in `layoutSubviews` as
/// `Int(bounds.width / cellWidth)` × `Int(bounds.height / cellHeight)`, so
/// the bounds are pinned to exactly `cols × cellWidth` by
/// `rows × cellHeight` plus a quarter-cell slack (float truncation would
/// otherwise lose a column at some sizes). Zoom is a transform on an outer
/// container: transforms never change `bounds`, so zooming never
/// re-derives the grid. `TerminalView.resize(cols:rows:)` and font changes
/// are off limits while streaming — both soft-reset the terminal, dropping
/// the modes and scroll region the Mac's bytes set up.
final class MirrorTerminalView: TerminalView, UIGestureRecognizerDelegate {
  private(set) var gridCols: Int
  private(set) var gridRows: Int
  /// Called when the scrollback position moves: `true` while the view
  /// shows the live bottom of the buffer.
  var onFollowingBottomChange: ((Bool) -> Void)?
  private(set) var isFollowingBottom = true
  /// UIScrollView adjusts `contentOffset` inside `super.init`, before the
  /// terminal exists.
  private var isReady = false

  /// Called with the rows a swipe over a full-screen program crossed
  /// (positive toward earlier content) and one wheel report for that
  /// direction when the program tracks the mouse.
  var onProgramScroll: ((_ rows: Int, _ wheel: String?) -> Void)?
  private let programPan = UIPanGestureRecognizer()
  private var programTravel = TerminalProgramScroll.Travel()
  private var programMomentum: CADisplayLink?
  private var programVelocity: CGFloat = 0
  /// The scroll view that zooms this view, whose pan waits for
  /// `programPan` to fail.
  private weak var outerScrollView: UIScrollView?
  /// Set while `wheelReport` asks SwiftTerm to encode a report, so `send`
  /// keeps the bytes instead of dropping them.
  private var capturedReport: [UInt8]?

  /// Fraction of a cell added to the pinned bounds.
  private static let slack: CGFloat = 0.25
  static let scrollbackRows = 2000

  init(cols: Int, rows: Int, font: UIFont) {
    gridCols = cols
    gridRows = rows
    // A zero frame keeps SwiftTerm on the options' grid instead of one
    // derived from a frame.
    super.init(
      frame: .zero, font: font,
      options: TerminalOptions(cols: cols, rows: rows, scrollback: Self.scrollbackRows))
    inputAccessoryView = nil
    inputView = nil
    // Taps would otherwise become mouse reports, which `send` drops anyway;
    // this keeps them from being consumed as clicks at all.
    allowMouseReporting = false
    isScrollEnabled = true
    showsHorizontalScrollIndicator = false
    apply(TerminalThemeStore.shared.theme)
    NotificationCenter.default.addObserver(
      self, selector: #selector(themeDidChange), name: TerminalThemeStore.didChange, object: nil)
    accessibilityIdentifier = "terminal-text"
    programPan.addTarget(self, action: #selector(programPanned))
    programPan.delegate = self
    programPan.maximumNumberOfTouches = 1
    addGestureRecognizer(programPan)
    isReady = true
    setGrid(cols: cols, rows: rows)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The visible screen as text, so VoiceOver and UI tests can read what
  /// the pane shows.
  override var accessibilityValue: String? {
    get { accessibilityPageContent() }
    set {}
  }

  // MARK: - Rendering

  /// SwiftTerm's Metal renderer draws cells as GPU quads from a glyph
  /// atlas: a busy agent redraws the screen many times a second, and the
  /// CoreGraphics path rebuilds and rasterizes every changed row on the
  /// CPU. SwiftTerm falls back to CoreGraphics on its own if Metal fails.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else {
      stopProgramMomentum()
      return
    }
    deferOuterPan()
    guard !isUsingMetalRenderer else { return }
    try? setUseMetal(true)
  }

  /// The raster scale for the current zoom, applied to the Metal view too:
  /// its drawable follows its own scale factor, not this view's.
  func setRasterScale(_ scale: CGFloat) {
    contentScaleFactor = scale
    for case let metal as MTKView in subviews {
      metal.contentScaleFactor = scale
    }
    setNeedsDisplay()
  }

  // MARK: - Render only

  override var canBecomeFirstResponder: Bool { false }
  override var canBecomeFocused: Bool { false }

  /// Replies to queries in the stream (DA, CPR, DSR) and mouse reports.
  /// The Mac's surface already answers the queries; answering again would
  /// type the replies into the shell a second time.
  override func send(source: Terminal, data: ArraySlice<UInt8>) {
    capturedReport?.append(contentsOf: data)
  }

  override var contentOffset: CGPoint {
    didSet { updateFollowingBottom() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateFollowingBottom()
  }

  private func updateFollowingBottom() {
    guard isReady else { return }
    let bottom = max(0, contentSize.height - bounds.height)
    let following = contentOffset.y >= bottom - cellSize.height / 2
    guard following != isFollowingBottom else { return }
    isFollowingBottom = following
    onFollowingBottomChange?(following)
  }

  /// Scrolls the scrollback back to the live screen.
  func scrollToLiveBottom() {
    let bottom = max(0, contentSize.height - bounds.height)
    setContentOffset(CGPoint(x: 0, y: bottom), animated: true)
  }

  // MARK: - Scrolling a full-screen program

  /// A full-screen program draws on the alternate screen, which has no
  /// scrollback: a swipe there would move nothing.
  private var showsFullScreenProgram: Bool { getTerminal().isCurrentBufferAlternate }

  /// The zooming scroll view's pan waits for `programPan`, which fails at
  /// once outside a full-screen program, so both never move together.
  private func deferOuterPan() {
    var ancestor = superview
    while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
    guard let outer = ancestor as? UIScrollView, outer !== outerScrollView else { return }
    outerScrollView = outer
    outer.panGestureRecognizer.require(toFail: programPan)
  }

  /// A vertical swipe over a full-screen program, unless the zoomed
  /// viewport itself still has room to move that way: the viewport pans to
  /// its edge first, as nested scroll views do.
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === programPan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
    guard showsFullScreenProgram, onProgramScroll != nil, !hasActiveSelection else { return false }
    let velocity = programPan.velocity(in: self)
    guard abs(velocity.y) > abs(velocity.x) else { return false }
    if let outer = outerScrollView {
      let top = -outer.adjustedContentInset.top
      let bottom = max(top, outer.contentSize.height - outer.bounds.height + outer.adjustedContentInset.bottom)
      let offset = outer.contentOffset.y
      // The finger moving down shows what is above.
      if velocity.y > 0 ? offset > top + 1 : offset < bottom - 1 { return false }
    }
    return true
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    // This view's own scroll pan has nothing to scroll on the alternate
    // screen, but would still claim the touch.
    gestureRecognizer === programPan && other === panGestureRecognizer
  }

  @objc private func programPanned() {
    switch programPan.state {
    case .began:
      stopProgramMomentum()
      programTravel.reset()
      programPan.setTranslation(.zero, in: self)
    case .changed:
      // In this view's own points: the zoom scales the rows with them.
      scrollProgram(byTravel: programPan.translation(in: self).y)
      programPan.setTranslation(.zero, in: self)
    case .ended:
      startProgramMomentum(velocity: programPan.velocity(in: self).y)
    default:
      break
    }
  }

  private func scrollProgram(byTravel points: CGFloat) {
    guard showsFullScreenProgram else {
      stopProgramMomentum()
      return
    }
    let rows = programTravel.rows(forTravel: points, rowHeight: cellSize.height)
    guard rows != 0 else { return }
    onProgramScroll?(rows, wheelReport(up: rows > 0))
  }

  /// One wheel report at the middle of the screen, in the encoding the
  /// program asked for; nil when it does not track the mouse, or the
  /// encoding is not text (X10 beyond column 95).
  private func wheelReport(up: Bool) -> String? {
    let terminal = getTerminal()
    guard terminal.mouseMode != .off else { return nil }
    let flags = terminal.encodeButton(button: up ? 4 : 5, release: false, shift: false, meta: false, control: false)
    capturedReport = []
    terminal.sendEvent(buttonFlags: flags, x: terminal.cols / 2, y: terminal.rows / 2)
    let report = capturedReport ?? []
    capturedReport = nil
    guard !report.isEmpty, report.allSatisfy({ $0 < 0x80 }) else { return nil }
    return String(bytes: report, encoding: .utf8)
  }

  /// A flick keeps scrolling and slows down, like a scroll view.
  private func startProgramMomentum(velocity: CGFloat) {
    guard abs(velocity) > 150 else { return }
    programVelocity = velocity
    let link = CADisplayLink(target: self, selector: #selector(programMomentumTick))
    link.add(to: .main, forMode: .common)
    programMomentum = link
  }

  @objc private func programMomentumTick(_ link: CADisplayLink) {
    let elapsed = link.targetTimestamp - link.timestamp
    scrollProgram(byTravel: programVelocity * elapsed)
    // UIScrollView's normal deceleration rate, per millisecond.
    programVelocity *= pow(0.998, elapsed * 1000)
    if abs(programVelocity) < 40 { stopProgramMomentum() }
  }

  private func stopProgramMomentum() {
    programMomentum?.invalidate()
    programMomentum = nil
    programVelocity = 0
  }

  /// A touch stops a flick, as it stops a scroll view.
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    stopProgramMomentum()
    super.touchesBegan(touches, with: event)
  }

  // MARK: - Fixed grid

  /// One cell in points. SwiftTerm's cell dimension is internal, but
  /// `getOptimalFrameSize()` is public and is exactly it times the grid.
  var cellSize: CGSize {
    let terminal = getTerminal()
    let optimal = getOptimalFrameSize().size
    guard terminal.cols > 0, terminal.rows > 0 else { return CGSize(width: 7, height: 14) }
    return CGSize(width: optimal.width / CGFloat(terminal.cols), height: optimal.height / CGFloat(terminal.rows))
  }

  /// The grid's drawn size in points, without the slack.
  var gridPointSize: CGSize {
    let cell = cellSize
    return CGSize(width: cell.width * CGFloat(gridCols), height: cell.height * CGFloat(gridRows))
  }

  /// Sets the grid by pinning `bounds`, never with
  /// `TerminalView.resize(cols:rows:)`, which also soft-resets.
  func setGrid(cols: Int, rows: Int) {
    gridCols = max(cols, 1)
    gridRows = max(rows, 1)
    let cell = cellSize
    let size = CGSize(
      width: cell.width * (CGFloat(gridCols) + Self.slack),
      height: cell.height * (CGFloat(gridRows) + Self.slack))
    // `bounds`, not `frame`: the frame is undefined under a zoom transform.
    bounds = CGRect(origin: bounds.origin, size: size)
    setNeedsLayout()
    layoutIfNeeded()
  }

  /// A blank screen at a new grid, as a stream `reset` asks for. The full
  /// reset (RIS) clears modes, scroll region, alternate screen and
  /// scrollback, so the snapshot bytes that follow start from nothing.
  func resetScreen(cols: Int, rows: Int) {
    feed(byteArray: Self.fullReset[...])
    setGrid(cols: cols, rows: rows)
  }

  /// `ESC c`, then clear the scrollback: RIS alone keeps SwiftTerm's
  /// scrollback lines.
  private static let fullReset: [UInt8] = Array("\u{1B}c\u{1B}[3J".utf8)

  // MARK: - Theme

  @objc private func themeDidChange() {
    apply(TerminalThemeStore.shared.theme)
  }

  /// Draws in the Mac's colours. Safe while streaming: it changes what
  /// the default and ANSI colours mean, not the screen's cells or modes.
  private func apply(_ theme: TerminalTheme) {
    installColors(theme.palette.map(\.terminalColor))
    let background = theme.background.uiColor
    nativeBackgroundColor = background
    nativeForegroundColor = theme.foreground.uiColor
    caretColor = (theme.cursor ?? theme.foreground).uiColor.withAlphaComponent(0.85)
    // SwiftTerm paints default-background cells from the layer.
    layer.backgroundColor = background.cgColor
    backgroundColor = background
    setNeedsDisplay()
  }
}
