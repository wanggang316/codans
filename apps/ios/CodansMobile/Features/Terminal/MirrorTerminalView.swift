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
final class MirrorTerminalView: TerminalView, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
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
  private var follower = TerminalProgramScroll.Follower()
  /// Rows the program scrolled inside a synchronized update that is still
  /// open: SwiftTerm has not drawn them, so the shift must not move yet.
  private var undrawnScrolledLines = 0
  private var programSettle: DispatchWorkItem?
  /// The rows the program scrolls, as it last set them (1-based). The rows
  /// outside (Claude Code's input box and status line) stay put.
  private var programRegion: ClosedRange<Int>?
  /// Pictures of the rows outside `programRegion`, over this view while it
  /// is shifted.
  private var fixedRowCovers: [UIView] = []
  /// Blank strips over this view's own rows outside `programRegion`, which
  /// move with it into the region and would show there twice.
  private var fixedRowBlinds: [UIView] = []
  /// The mask the shifted view shows through, and where it sits at rest.
  private var scrollWindow: CALayer?
  private var scrollWindowRest: CGRect = .zero
  private var programMomentum: CADisplayLink?
  private var programVelocity: CGFloat = 0
  private let hitchMonitor = TerminalScrollHitchMonitor()
  /// Whether a swipe or its flick is scrolling a full-screen program. The
  /// program redraws for every row, and the viewport must not follow the
  /// cursor through those redraws.
  var isScrollingProgram: Bool {
    programPan.state == .began || programPan.state == .changed || programMomentum != nil || programSettle != nil
  }
  /// The scroll view that zooms this view, whose pan waits for
  /// `programPan` to fail.
  private weak var outerScrollView: UIScrollView?
  /// Set while `wheelReport` asks SwiftTerm to encode a report, so `send`
  /// keeps the bytes instead of dropping them.
  private var capturedReport: [UInt8]?

  /// Asked when the edit menu opens: what Paste does with the pasteboard's
  /// text, or nil while the device may not type.
  var pasteHandler: (() -> ((String) -> Void)?)?
  private let selectPress = UILongPressGestureRecognizer()
  private let selectDoubleTap = UITapGestureRecognizer()
  private let deselectTap = UITapGestureRecognizer()
  private lazy var editMenu = UIEditMenuInteraction(delegate: self)
  /// The word a long press started on; a drag extends the selection from
  /// it.
  private var selectionAnchor: TerminalTextSelection.Span?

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
    installSelectionGestures()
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
    if gestureRecognizer === deselectTap { return hasActiveSelection }
    guard gestureRecognizer === programPan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
    guard showsFullScreenProgram, onProgramScroll != nil, !hasActiveSelection else { return false }
    let velocity = programPan.velocity(in: self)
    guard abs(velocity.y) > abs(velocity.x) else { return false }
    // With the keyboard up the grid is taller than the view by design
    // (D69) and the viewport rests on the cursor's rows: a swipe there is
    // for the program, not for the rows the keyboard covers.
    if let outer = outerScrollView, !SoftwareKeyboard.shared.isUp {
      let top = -outer.adjustedContentInset.top
      let bottom = max(top, outer.contentSize.height - outer.bounds.height + outer.adjustedContentInset.bottom)
      let offset = outer.contentOffset.y
      // Room for less than a row is not room: the pinned bounds carry a
      // quarter-cell slack, so the viewport can always move a few points.
      let row = cellSize.height * outer.zoomScale
      // The finger moving down shows what is above.
      if velocity.y > 0 ? offset > top + row : offset < bottom - row { return false }
    }
    return true
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    // This view's own pans would claim the touch first: its scroll pan,
    // which has nothing to scroll on the alternate screen, and the pan
    // SwiftTerm installs while a program tracks the mouse, whose reports
    // `send` drops.
    if gestureRecognizer === programPan { return other.view === self && other is UIPanGestureRecognizer }
    // The selection gestures ride along with SwiftTerm's own taps and the
    // screen's tap.
    return gestureRecognizer === selectDoubleTap || gestureRecognizer === deselectTap
      || (gestureRecognizer === selectPress && other is UILongPressGestureRecognizer)
  }

  @objc private func programPanned() {
    switch programPan.state {
    case .began:
      stopProgramMomentum()
      cancelProgramSettle()
      programPan.setTranslation(.zero, in: self)
    case .changed:
      // In this view's own points: the zoom scales the rows with them.
      scrollProgram(byTravel: programPan.translation(in: self).y)
      programPan.setTranslation(.zero, in: self)
    case .ended:
      startProgramMomentum(velocity: programPan.velocity(in: self).y)
      if programMomentum == nil { programScrollEnded() }
    case .cancelled, .failed:
      programScrollEnded()
    default:
      break
    }
  }

  private func scrollProgram(byTravel points: CGFloat) {
    guard showsFullScreenProgram else {
      stopProgramMomentum()
      forgetProgram()
      return
    }
    cancelProgramSettle()
    // On every step, not only when rows are asked for: the shift is taken
    // back in the frame a scroll is fed, so that scroll must be drawn in
    // that frame too, also while a program that ran ahead is waited for.
    noteUserInput()
    let rows = follower.travel(points, rowHeight: cellSize.height, now: CACurrentMediaTime())
    shiftForProgramScroll(animated: follower.didJump)
    askProgramToScroll(rows)
  }

  private func askProgramToScroll(_ rows: Int) {
    guard rows != 0 else { return }
    onProgramScroll?(rows, wheelReport(up: rows > 0))
    // After the report left: the monitor stops itself while no swipe is
    // being measured.
    hitchMonitor.start()
  }

  /// Tells SwiftTerm the user just acted, so it draws what the program
  /// answers as soon as it is fed. Otherwise every feed waits a frame
  /// (16.7 ms) before it is drawn, to gather output split across reads,
  /// which a stream frame already is.
  ///
  /// `send(data:)` is the only public way in: it opens SwiftTerm's 150 ms
  /// "echo" window and hands the (empty) bytes to a delegate this view
  /// does not have.
  private func noteUserInput() {
    send(data: [])
  }

  /// Program output is about to be fed. While a swipe scrolls the program
  /// it is drawn in the frame the shift is taken back: a frame later, the
  /// rows would jump back and forth.
  func programOutputWillFeed() {
    if isScrollingProgram { noteUserInput() }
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
    // Shifted by the point, the tail glides to a stop. In whole rows it
    // would be a row every third of a second by then, so it ends sooner.
    if abs(programVelocity) < (follower.isAnswered ? 40 : 150) { stopProgramMomentum() }
  }

  private func stopProgramMomentum() {
    guard let link = programMomentum else { return }
    link.invalidate()
    programMomentum = nil
    programVelocity = 0
    programScrollEnded()
  }

  // MARK: - Following the finger by the point

  /// Shifts the screen by the travel the program has not shown yet (see
  /// `TerminalProgramScroll.Follower`). A transform, like the zoom: it
  /// never changes `bounds`, which are the grid.
  private func shiftForProgramScroll(animated: Bool) {
    let offset = follower.offset(rowHeight: cellSize.height)
    let target = CGAffineTransform(translationX: 0, y: offset)
    guard transform != target else { return }
    if !target.isIdentity { coverFixedRows() }
    guard animated else {
      transform = target
      moveScrollWindow(toOffset: offset, eased: false)
      if target.isIdentity, !isScrollingProgram { uncoverFixedRows() }
      return
    }
    UIView.animate(
      withDuration: Self.shiftEase, delay: 0,
      options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
    ) {
      self.transform = target
    } completion: { _ in
      if self.transform.isIdentity, !self.isScrollingProgram { self.uncoverFixedRows() }
    }
    moveScrollWindow(toOffset: offset, eased: true)
  }

  private static let shiftEase: TimeInterval = 0.2

  /// Keeps the window the shifted screen shows through over the program's
  /// scroll region at rest: the mask is in this view's coordinates, which
  /// the shift moves, so it goes the other way by as much. It is only ever
  /// moved: a mask that changes size is laid out again every frame, and the
  /// screen stopped for a third of a second when the finger lifted.
  ///
  /// While the shift eases away the window rests on the region, and the
  /// strip at its edge fills as the rows come back.
  private func moveScrollWindow(toOffset offset: CGFloat, eased: Bool) {
    guard let window = scrollWindow else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    window.position = CGPoint(x: scrollWindowRest.midX, y: scrollWindowRest.midY - (eased ? 0 : offset))
    CATransaction.commit()
  }

  /// Keeps the rows the program does not scroll where they are while the
  /// screen is shifted: the whole view moves, so a picture of those rows,
  /// taken before it does, lies over them in the view above. They show
  /// what they showed when the swipe began until it ends.
  private func coverFixedRows() {
    guard scrollWindow == nil, let superview else { return }
    // A program that set no region scrolls its whole screen.
    let region = programRegion ?? 1...max(getTerminal().rows, 1)
    let cell = cellSize.height
    let top = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: CGFloat(region.lowerBound - 1) * cell)
    let bottomEdge = bounds.minY + CGFloat(region.upperBound) * cell
    let bottom = CGRect(x: bounds.minX, y: bottomEdge, width: bounds.width, height: bounds.maxY - bottomEdge)
    for rect in [top, bottom] where rect.height > 0.5 {
      guard let cover = resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else {
        continue
      }
      // Where the rows rest, whatever the shift is now: a region first
      // learned in the middle of a swipe is covered then.
      cover.frame = CGRect(
        x: center.x - bounds.width / 2 + rect.minX - bounds.minX,
        y: center.y - bounds.height / 2 + rect.minY - bounds.minY,
        width: rect.width, height: rect.height)
      cover.isUserInteractionEnabled = false
      superview.insertSubview(cover, aboveSubview: self)
      fixedRowCovers.append(cover)
      // This view's own copy of those rows moves into the region with the
      // shift. A blank strip over it leaves the region's edge empty there,
      // as past the end of a scroll view.
      let blind = UIView(frame: rect)
      blind.backgroundColor = nativeBackgroundColor
      blind.isUserInteractionEnabled = false
      addSubview(blind)
      fixedRowBlinds.append(blind)
    }
    // The shifted view shows only where its scroll region is at rest:
    // rows shifted past the region's edge would show beyond the covers.
    let window = CALayer()
    window.backgroundColor = UIColor.black.cgColor
    scrollWindowRest = CGRect(x: bounds.minX, y: top.maxY, width: bounds.width, height: bottom.minY - top.maxY)
    window.frame = scrollWindowRest
    layer.mask = window
    scrollWindow = window
  }

  private func uncoverFixedRows() {
    fixedRowCovers.forEach { $0.removeFromSuperview() }
    fixedRowCovers.removeAll()
    fixedRowBlinds.forEach { $0.removeFromSuperview() }
    fixedRowBlinds.removeAll()
    if scrollWindow != nil {
      layer.mask = nil
      scrollWindow = nil
    }
  }

  /// Program output was fed: move the shift back by the rows the program
  /// scrolled, in the frame that draws them.
  func programOutputFed(_ data: Data) {
    let output = TerminalProgramScroll.Follower.read(data)
    if output.switchesScreen {
      forgetProgram()
      return
    }
    if let region = output.region, region.upperBound <= getTerminal().rows, region != programRegion {
      programRegion = region
      // Learned in the middle of a swipe (the first one after the screen
      // started over): cover the rows it leaves out from now on.
      if scrollWindow != nil {
        // A cover taken now is a picture of the blank strip over the rows
        // it should show, so one already lying where it belongs is kept.
        let old = fixedRowCovers
        fixedRowCovers.removeAll()
        uncoverFixedRows()
        coverFixedRows()
        for cover in old {
          if let index = fixedRowCovers.firstIndex(where: { $0.frame.equalTo(cover.frame) }) {
            fixedRowCovers[index].removeFromSuperview()
            fixedRowCovers[index] = cover
          } else {
            cover.removeFromSuperview()
          }
        }
        moveScrollWindow(toOffset: transform.ty, eased: false)
      }
    }
    guard isScrollingProgram else { return }
    undrawnScrolledLines += output.lines
    guard undrawnScrolledLines != 0, !getTerminal().synchronizedOutputActive else { return }
    follower.scrolled(lines: undrawnScrolledLines, rowHeight: cellSize.height, now: CACurrentMediaTime())
    undrawnScrolledLines = 0
    shiftForProgramScroll(animated: false)
    // The row asked for on lifting has arrived: ease the rest away now.
    if programSettle != nil, !follower.isWaitingForAnswer { settleProgramScroll() }
  }

  /// The finger lifted and the flick, if any, ran out: ask for the row
  /// the finger was heading for, and ease what is left of the
  /// shift away once that row has come, or at once when none was asked for.
  private func programScrollEnded() {
    guard showsFullScreenProgram else {
      forgetProgram()
      return
    }
    askProgramToScroll(follower.release(rowHeight: cellSize.height, now: CACurrentMediaTime()))
    cancelProgramSettle()
    settleProgramScroll(after: follower.isWaitingForAnswer ? Self.settleWait : 0, insisting: true)
  }

  private static let settleWait: TimeInterval = 0.25

  /// Settles once `delay` has passed with no answer. `insisting`, travel
  /// the program still has not shown is asked for once more first: easing
  /// it away would move the screen back the way it came.
  private func settleProgramScroll(after delay: TimeInterval, insisting: Bool) {
    cancelProgramSettle()
    let settle = DispatchWorkItem { [weak self] in
      guard let self else { return }
      if insisting {
        let rows = follower.insist(rowHeight: cellSize.height, now: CACurrentMediaTime())
        if rows != 0 {
          noteUserInput()
          askProgramToScroll(rows)
          settleProgramScroll(after: Self.settleWait, insisting: false)
          return
        }
      }
      settleProgramScroll()
    }
    programSettle = settle
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: settle)
  }

  private func settleProgramScroll() {
    cancelProgramSettle()
    undrawnScrolledLines = 0
    follower.rest()
    if transform.isIdentity { uncoverFixedRows() } else { shiftForProgramScroll(animated: true) }
  }

  private func cancelProgramSettle() {
    programSettle?.cancel()
    programSettle = nil
  }

  /// Another program is about to draw (the alternate screen was entered
  /// or left, or the stream started over): nothing known about the last
  /// one holds.
  private func forgetProgram() {
    cancelProgramSettle()
    undrawnScrolledLines = 0
    programRegion = nil
    follower.forget()
    transform = .identity
    uncoverFixedRows()
  }

  /// A touch stops a flick, as it stops a scroll view.
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    stopProgramMomentum()
    super.touchesBegan(touches, with: event)
  }

  // MARK: - Selecting and copying

  /// SwiftTerm selects a word on a double tap and offers Copy through the
  /// responder chain, which needs the view to be first responder; this one
  /// never is (the keyboard belongs to `TerminalInputView`). So the
  /// selection gets its own gestures and an edit menu that needs no
  /// responder: a long press selects the word under the finger and a drag
  /// extends it, a double tap selects a word, and lifting offers Copy.
  private func installSelectionGestures() {
    selectPress.addTarget(self, action: #selector(selectPressed))
    selectPress.minimumPressDuration = 0.4
    selectPress.delegate = self
    addGestureRecognizer(selectPress)

    selectDoubleTap.addTarget(self, action: #selector(selectDoubleTapped))
    selectDoubleTap.numberOfTapsRequired = 2
    selectDoubleTap.delegate = self
    addGestureRecognizer(selectDoubleTap)

    deselectTap.addTarget(self, action: #selector(deselectTapped))
    deselectTap.delegate = self
    deselectTap.require(toFail: selectDoubleTap)
    // A tap has no time limit: lifting after a long press would count as
    // one and clear what the press just selected.
    deselectTap.require(toFail: selectPress)
    addGestureRecognizer(deselectTap)

    addInteraction(editMenu)
  }

  /// The cell under a point of this view, as a buffer position: the view
  /// scrolls over the whole buffer, so its rows count from the top of the
  /// scrollback.
  private func cell(at point: CGPoint) -> (col: Int, row: Int) {
    let cell = cellSize
    let terminal = getTerminal()
    let col = min(max(Int(point.x / cell.width), 0), terminal.cols - 1)
    return (col, max(Int(point.y / cell.height), 0))
  }

  /// The rows on screen as text, top to bottom.
  func screenLines() -> [String] {
    let terminal = getTerminal()
    return (0..<terminal.rows).map { row in
      String((0..<terminal.cols).map { terminal.getCharacter(col: $0, row: row) ?? " " })
    }
  }

  /// The characters of a buffer row that is on screen.
  private func characters(inRow row: Int) -> [Character] {
    let terminal = getTerminal()
    let screenRow = row - terminal.getTopVisibleRow()
    return (0..<terminal.cols).map { terminal.getCharacter(col: $0, row: screenRow) ?? " " }
  }

  @objc private func selectPressed() {
    let point = selectPress.location(in: self)
    let (col, row) = cell(at: point)
    switch selectPress.state {
    case .began:
      stopProgramMomentum()
      setScrollingEnabled(false)
      selectionAnchor = TerminalTextSelection.word(at: col, in: characters(inRow: row), row: row)
      // A press on empty space selects nothing and still offers the menu
      // (Paste, Select All).
      if let selectionAnchor { select(selectionAnchor) } else { clearSelection() }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    case .changed:
      guard let anchor = selectionAnchor else { return }
      select(anchor.extended(toCol: col, row: row))
    case .ended:
      selectionAnchor = nil
      setScrollingEnabled(true)
      presentEditMenu(at: point)
    case .cancelled, .failed:
      selectionAnchor = nil
      setScrollingEnabled(true)
      clearSelection()
    default:
      break
    }
  }

  /// A press that became a selection must not also scroll: the drag that
  /// follows extends the selection. Turned off for the press only, rather
  /// than making every pan wait for the press to fail, which would hold
  /// back each scroll.
  private func setScrollingEnabled(_ enabled: Bool) {
    panGestureRecognizer.isEnabled = enabled
    programPan.isEnabled = enabled
    outerScrollView?.panGestureRecognizer.isEnabled = enabled
  }

  /// SwiftTerm's selection ends before its end cell.
  private func select(_ span: TerminalTextSelection.Span) {
    setSelectionRange(
      start: Position(col: span.start.col, row: span.start.row),
      end: Position(col: span.end.col + 1, row: span.end.row))
    setNeedsDisplay()
  }

  /// SwiftTerm has selected the word by now; only the menu is missing.
  @objc private func selectDoubleTapped() {
    let point = selectDoubleTap.location(in: self)
    DispatchQueue.main.async { [weak self] in
      guard let self, self.hasActiveSelection else { return }
      self.presentEditMenu(at: point)
    }
  }

  @objc private func deselectTapped() {
    clearSelection()
    editMenu.dismissMenu()
    setNeedsDisplay()
  }

  private func presentEditMenu(at point: CGPoint) {
    editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
  }

  func editMenuInteraction(
    _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    var actions: [UIAction] = []
    if let text = getSelection(), !text.isEmpty {
      actions.append(UIAction(title: "Copy") { [weak self] _ in self?.copySelection() })
    }
    if let paste = pasteHandler?(), UIPasteboard.general.hasStrings {
      actions.append(
        UIAction(title: "Paste") { [weak self] _ in
          self?.clearSelection()
          if let text = UIPasteboard.general.string, !text.isEmpty { paste(text) }
        })
    }
    actions.append(
      UIAction(title: "Select All") { [weak self] _ in
        guard let self else { return }
        self.selectAll(nil)
        self.setNeedsDisplay()
        DispatchQueue.main.async { self.presentEditMenu(at: configuration.sourcePoint) }
      })
    return UIMenu(children: actions)
  }

  private func copySelection() {
    guard let text = getSelection(), !text.isEmpty else { return }
    UIPasteboard.general.string = text
    clearSelection()
    setNeedsDisplay()
    UINotificationFeedbackGenerator().notificationOccurred(.success)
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
    forgetProgram()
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
