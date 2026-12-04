import Foundation
import QuartzCore
import os

/// Times each stage of a swipe over a full-screen program, so a slow swipe
/// can be traced to its stage instead of guessed at.
///
/// A swipe scrolls the program on the Mac, and every step is a round trip:
/// the wheel report is sent, the Mac answers the call, the program redraws,
/// the redraw comes back as stream frames, the emulator parses them and the
/// screen is drawn. The probe stamps each of those on the phone:
///
/// - **answer**: from sending a report to the Mac's answer to that call. The
///   connection's round trip plus the Mac's handler; no program time.
/// - **first update**: from the swipe's first report to the first screen
///   update after it. The whole loop once; minus `answer` it is the
///   program's redraw plus the Mac's coalescing window.
/// - **updates**: screen updates during the swipe and the gaps between
///   them. This is what the eye sees: a gap of 100 ms is a visible stall
///   whatever caused it.
/// - **rows per update**: how far the screen jumps each time it changes.
/// - **bytes**: what the program writes per update, which the connection
///   must carry.
/// - **parse**: the emulator's time on the main thread for each frame.
/// - **hitch**: display frames the main thread missed during the swipe.
///
/// It collects only between a swipe's first report and shortly after its
/// last, and costs a few timestamps per stream frame. Each swipe's report
/// is logged; the screen shows it while `isShown` is on.
nonisolated final class TerminalScrollProbe: Sendable {
  static let shared = TerminalScrollProbe()

  /// Posted on the main queue after a swipe's report is ready.
  static let didReport = Notification.Name("TerminalScrollProbe.didReport")
  private static let shownKey = "terminal.scrollProbe.shown"

  /// Whether the terminal shows the last report.
  static var isShown: Bool {
    get { UserDefaults.standard.bool(forKey: shownKey) }
    set { UserDefaults.standard.set(newValue, forKey: shownKey) }
  }

  /// A swipe is over once nothing was sent for this long.
  private static let quiet: UInt64 = 700_000_000

  /// One swipe, measured.
  struct Report: Equatable, Sendable {
    var duration: Double
    var calls: Int
    var failedCalls: Int
    var rows: Int
    var answerMillis: [Double]
    var firstUpdateMillis: Double?
    var updateGapsMillis: [Double]
    var updates: Int
    var frames: Int
    var bytes: Int
    var parseMillis: [Double]
    var resets: Int
    var hitches: Int
    var worstHitchMillis: Double
    var route: String

    var updatesPerSecond: Double { duration > 0 ? Double(updates) / duration : 0 }
    var rowsPerUpdate: Double { updates > 0 ? Double(abs(rows)) / Double(updates) : 0 }
    var bytesPerUpdate: Int { updates > 0 ? bytes / updates : 0 }

    /// A few lines, for the log and the screen.
    var text: String {
      func stats(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "–" }
        let sorted = values.sorted()
        func at(_ quantile: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * quantile))] }
        return String(format: "%.0f / %.0f / %.0f", at(0.5), at(0.95), sorted[sorted.count - 1])
      }
      let first = firstUpdateMillis.map { String(format: "%.0f ms", $0) } ?? "–"
      return [
        String(format: "swipe %.1f s · %@ · %d calls (%d failed) · %d rows", duration, route, calls, failedCalls, rows),
        "answer ms (p50/p95/max): \(stats(answerMillis))",
        "first update: \(first)",
        String(format: "updates: %d · %.0f /s · %.1f rows each", updates, updatesPerSecond, rowsPerUpdate),
        "update gap ms (p50/p95/max): \(stats(updateGapsMillis))",
        String(
          format: "bytes: %d KB · %d per update · %.0f KB/s", bytes / 1024, bytesPerUpdate,
          duration > 0 ? Double(bytes) / 1024 / duration : 0),
        "parse ms (p50/p95/max): \(stats(parseMillis)) · \(frames) frames",
        String(format: "hitches: %d · worst %.0f ms · resets: %d", hitches, worstHitchMillis, resets),
      ].joined(separator: "\n")
    }
  }

  private struct Swipe {
    var start: UInt64
    var lastSend: UInt64
    var lastEvent: UInt64
    var calls = 0
    var failedCalls = 0
    var rows = 0
    var answers: [Double] = []
    var firstUpdate: Double?
    var lastUpdate: UInt64?
    var gaps: [Double] = []
    var updates = 0
    var frames = 0
    var bytes = 0
    var parses: [Double] = []
    var resets = 0
    var hitches = 0
    var worstHitch = 0.0
  }

  private struct State {
    var swipe: Swipe?
    var generation = 0
    var last: Report?
    var route = "?"
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let logger = Logger(subsystem: "com.gumpw.codans.mobile", category: "scroll-probe")

  private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
  private static func millis(_ from: UInt64, _ to: UInt64) -> Double { Double(to &- from) / 1_000_000 }

  /// The last swipe's report.
  var lastReport: Report? { state.withLock { $0.last } }

  /// How the session reaches the Mac ("lan", "relay", with "+mux"), for
  /// the report.
  func setRoute(_ route: String) {
    state.withLock { $0.route = route }
  }

  /// A scroll call is leaving with `rows` rows. Returns the stamp to hand
  /// back to `answered`.
  func sent(rows: Int) -> UInt64 {
    let now = Self.now()
    let generation = state.withLock { state -> Int in
      if state.swipe == nil { state.swipe = Swipe(start: now, lastSend: now, lastEvent: now) }
      state.swipe?.calls += 1
      state.swipe?.rows += rows
      state.swipe?.lastSend = now
      state.swipe?.lastEvent = now
      state.generation += 1
      return state.generation
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(Self.quiet))) { [self] in
      finish(generation: generation)
    }
    return now
  }

  /// The Mac answered the call stamped `stamp`.
  func answered(_ stamp: UInt64, failed: Bool) {
    let now = Self.now()
    state.withLock { state in
      guard state.swipe != nil else { return }
      state.swipe?.answers.append(Self.millis(stamp, now))
      if failed { state.swipe?.failedCalls += 1 }
    }
  }

  /// A stream frame of `bytes` was parsed in `parseNanos`; `updatesScreen`
  /// is false while a synchronized update is still open, when the emulator
  /// draws nothing.
  func frame(bytes: Int, parseNanos: UInt64, updatesScreen: Bool) {
    let now = Self.now()
    state.withLock { state in
      guard var swipe = state.swipe else { return }
      swipe.frames += 1
      swipe.bytes += bytes
      swipe.parses.append(Double(parseNanos) / 1_000_000)
      swipe.lastEvent = now
      if updatesScreen {
        swipe.updates += 1
        if swipe.firstUpdate == nil { swipe.firstUpdate = Self.millis(swipe.start, now) }
        if let last = swipe.lastUpdate { swipe.gaps.append(Self.millis(last, now)) }
        swipe.lastUpdate = now
      }
      state.swipe = swipe
    }
  }

  /// The stream started over from a snapshot (it fell too far behind).
  func streamReset() {
    state.withLock { $0.swipe?.resets += 1 }
  }

  /// The main thread delivered a display frame `lateMillis` after it was
  /// due.
  func hitch(lateMillis: Double) {
    state.withLock { state in
      guard state.swipe != nil else { return }
      state.swipe?.hitches += 1
      let worst = state.swipe?.worstHitch ?? 0
      state.swipe?.worstHitch = max(worst, lateMillis)
    }
  }

  /// Whether a swipe is being measured.
  var isMeasuring: Bool { state.withLock { $0.swipe != nil } }

  private func finish(generation: Int) {
    let report = state.withLock { state -> Report? in
      guard state.generation == generation, let swipe = state.swipe else { return nil }
      state.swipe = nil
      // Up to the last report or frame, not to this timer.
      let end = max(swipe.lastEvent, swipe.lastSend)
      let report = Report(
        duration: Self.millis(swipe.start, end) / 1000, calls: swipe.calls, failedCalls: swipe.failedCalls,
        rows: swipe.rows, answerMillis: swipe.answers, firstUpdateMillis: swipe.firstUpdate,
        updateGapsMillis: swipe.gaps, updates: swipe.updates, frames: swipe.frames, bytes: swipe.bytes,
        parseMillis: swipe.parses, resets: swipe.resets, hitches: swipe.hitches,
        worstHitchMillis: swipe.worstHitch, route: state.route)
      state.last = report
      return report
    }
    guard let report else { return }
    logger.notice("\(report.text, privacy: .public)")
    NotificationCenter.default.post(name: Self.didReport, object: nil)
  }
}

/// Watches the display's frames while a swipe is measured and reports the
/// ones the main thread delivered late.
@MainActor
final class TerminalScrollHitchMonitor {
  private var link: CADisplayLink?
  private var lastTimestamp: CFTimeInterval = 0

  func start() {
    guard link == nil else { return }
    lastTimestamp = 0
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    defer { lastTimestamp = link.timestamp }
    guard TerminalScrollProbe.shared.isMeasuring else {
      stop()
      return
    }
    guard lastTimestamp > 0 else { return }
    let expected = link.targetTimestamp - link.timestamp
    let actual = link.timestamp - lastTimestamp
    // More than half a frame over is a frame the display did not get.
    if expected > 0, actual > expected * 1.5 {
      TerminalScrollProbe.shared.hitch(lateMillis: (actual - expected) * 1000)
    }
  }
}
