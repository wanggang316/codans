import CodansIPC
import ComposableArchitecture
import Foundation

/// One pane's live terminal: the `pane.attachStream` byte stream rendered
/// into a `TerminalScreenModel`, key input batched into
/// `terminal.sendEvents`, and the tab and pane actions of the pane screen.
///
/// Stream: a `reset` starts a new epoch on a blank grid; `output` and
/// `resized` apply only within the epoch of the last reset, so a resync is
/// idempotent. When the connection drops the last screen stays, dimmed,
/// and the next connection attaches again and resyncs from a fresh reset.
///
/// Input: one ordered queue, flushed about every 8 ms, one call in flight.
/// Nothing is queued while disconnected and a failed batch is dropped, not
/// replayed — keys typed at a shell that has since moved on could run the
/// wrong command.
///
/// Seat: from a Mac that supports it (protocol minor 4) an interactive
/// device attaches with its own grid, so the Mac opens a terminal seat for
/// it at the pane's session. A pane nobody can see on the Mac takes this
/// device's size at once; one that is on screen there keeps the Mac's
/// layout until this device types or asks to fit it (D68), so looking at
/// a pane on the phone does not disturb the Mac. The Mac takes the pane
/// back when someone types or takes over there; the pane then shows the
/// Mac's grid under an in-use notice until this device takes over again,
/// by its button or by typing. Keys go through the seat as
/// bytes this device encodes from its own emulator's modes, which also
/// works for a pane not open on the Mac.
@Reducer
struct TerminalStreamFeature {
  @ObservableState
  struct State: Equatable {
    let paneID: String
    var permission: IPC.RemotePermission
    var isConnected: Bool
    var phase: Phase = .connecting
    var grid: Grid?
    /// Epoch of the last applied `reset`. Frames of any other epoch are
    /// stale and dropped.
    var epoch: Int?
    var fidelity: IPC.TerminalStreamFidelity = .exact
    /// Stream attempts that ended without a frame, since the last frame.
    var attachFailures = 0
    /// Whether a stream is open or opening, so reappearing does not resync.
    var isAttached = false

    /// Whether the Mac gives this device a terminal seat (protocol minor 4).
    var supportsSeats = false
    /// This device's grid at its text size, from the screen's layout.
    var seat: Grid?
    /// Attaching waits briefly for `seat`, so the stream opens with one.
    var isWaitingForSeat = false
    /// Whether the open stream asked for a seat.
    var isAttachedWithSeat = false
    /// The Mac could not give this pane a seat; keys go through the Mac's
    /// surface as before.
    var isSeatUnavailable = false
    /// A take-over was asked for and the pane has not taken this device's
    /// size yet.
    var isTakingOver = false
    /// This device's grid changed (the keyboard, a rotation) while the
    /// pane was fitted to it, and the pane has not followed yet. Until it
    /// does the pane's grid differs from `seat` without the Mac having
    /// taken the pane, so the in-use notice stays away.
    var isSeatSizePending = false
    /// The pane has been at this device's size since the stream opened.
    /// Until then a pane at the Mac's size is one this device only looks
    /// at, not one the Mac took from it.
    var hasHeldPaneSize = false

    var outbox: [IPC.TerminalInputEvent] = []
    var isFlushScheduled = false
    var isSending = false
    /// Wheel reports of a swipe over a full-screen program that have not
    /// left yet. They do not go through `outbox`: see `sendProgramScroll`.
    var programScroll = TerminalProgramScroll.Pending()
    /// A scroll call left less than `programScrollPace` ago.
    var isProgramScrollPaced = false
    /// Scroll calls the Mac has not answered yet.
    var programScrollsInFlight = 0
    var modifiers = ModifierLatch()
    var composeDraft = ""
    /// Compose text queued or in flight, restored into the draft if its
    /// batch fails.
    var composePending: String?
    var notice: Notice?
    var toast: String?

    /// Where the pane sits, for the tab and pane actions. Nil until the
    /// hierarchy lists the pane.
    var location: PaneLocator?
    var isManaging = false
    /// Where a finished tab or pane action wants the screen to go; the
    /// view performs it and reports back with `navigationHandled`.
    var navigation: Navigation?

    let screen: TerminalScreenModel
    /// Scopes this store's effects: two windows may show the same pane,
    /// and cancel IDs are shared by every store in the process.
    let instance: UUID

    init(
      paneID: String,
      permission: IPC.RemotePermission,
      isConnected: Bool,
      screen: TerminalScreenModel = TerminalScreenModel(),
      instance: UUID = UUID()
    ) {
      self.paneID = paneID
      self.permission = permission
      self.isConnected = isConnected
      self.screen = screen
      self.instance = instance
    }

    var isInteractive: Bool { permission == .interactive }

    /// Whether this device may have a seat at the pane.
    var wantsSeat: Bool { supportsSeats && isInteractive }

    /// Keys go through the seat rather than the Mac's surface.
    var typesThroughSeat: Bool { wantsSeat && !isSeatUnavailable }

    /// The pane is laid out for this device's screen right now.
    var isFittedToDevice: Bool {
      guard let seat, let grid else { return false }
      return typesThroughSeat && grid == seat
    }

    /// The pane is this device's to size: fitted, or following a change
    /// of this device's grid. What the screen shows as "fitted", so the
    /// keyboard coming up does not blink it off and on.
    var holdsPaneSize: Bool { isFittedToDevice || isSeatSizePending }

    /// The pane is at another size than this device's, and not on its way
    /// to this device's.
    private var isAtMacSize: Bool {
      guard typesThroughSeat, isAttachedWithSeat, phase == .live, !isSeatSizePending, let seat, let grid else {
        return false
      }
      return grid != seat
    }

    /// The Mac took the pane back from this device: someone typed or took
    /// over there. The pane shows the Mac's grid under the in-use notice
    /// until this device takes over again.
    var isInUseOnMac: Bool { isAtMacSize && hasHeldPaneSize }

    /// This device opened the pane and has not typed in it: it shows the
    /// Mac's layout, as it is on the Mac, until a key or Fit takes it
    /// over (D68).
    var isShowingMacLayout: Bool { isAtMacSize && !hasHeldPaneSize }

    /// Keys go out only over a live connection to a pane still running.
    var canSendInput: Bool {
      guard isInteractive, isConnected else { return false }
      if case .exited = phase { return false }
      return true
    }

    /// Why input is off, for an interactive device; nil while it is on.
    var inputDisabledReason: String? {
      guard isInteractive else { return nil }
      if !isConnected { return "Reconnecting — keys aren't sent while offline." }
      if case .exited = phase { return "The process in this pane has exited." }
      return nil
    }

    /// Whether the last screen is shown dimmed under a reconnect overlay.
    var isStale: Bool {
      phase == .reconnecting || (!isConnected && grid != nil)
    }
  }

  struct Grid: Equatable {
    var cols: Int
    var rows: Int
  }

  enum Phase: Equatable {
    /// Waiting for the first `reset`.
    case connecting
    case live
    /// The stream dropped; the last screen stays until the resync.
    case reconnecting
    /// The pane's process ended; no more frames come.
    case exited(reason: String)
    /// Attaching kept failing while the connection itself was fine.
    case failed(String)
  }

  enum Notice: Equatable {
    /// The Mac has no live terminal for the pane, so keys cannot be
    /// encoded until it is opened there.
    case paneNotOpenOnMac
  }

  enum Navigation: Equatable {
    /// Show this pane once the hierarchy lists it.
    case showPane(String)
    /// The pane on screen is gone; pick another.
    case paneClosed
  }

  enum Management: Equatable {
    case paneCreated(paneID: String)
    case tabRenamed
    case paneClosed
    case tabClosed
    case openedOnMac
  }

  enum Action: BindableAction, Equatable {
    case binding(BindingAction<State>)
    /// Lifetime of the visible view.
    case task
    case connectionChanged(Bool)
    case permissionChanged(IPC.RemotePermission)
    case locationChanged(PaneLocator?)
    case frameReceived(IPC.TerminalStreamFrame)
    case streamEnded(RemoteFailure?)
    case retryAttach
    case seatSupportChanged(Bool)
    /// The screen's grid at the device's text size.
    case seatSizeChanged(Grid)
    case seatWaitExpired
    case seatSizeSettled
    /// The pane did not take this device's new grid in time.
    case seatSizePendingExpired
    /// Take the pane's size now, or give it back to the Mac.
    case fitToDeviceTapped
    case giveSizeBackTapped
    /// The pane kept the Mac's size after a take-over.
    case takeOverExpired
    /// The app left the screen; nobody is using this device's size.
    case movedToBackground
    case seatCallFailed(RemoteFailure)
    case seatInputFailed([IPC.TerminalInputEvent], RemoteFailure)

    /// Text from the keyboard or the key bar's symbol keys.
    case textTyped(String)
    /// A named key from the key bar or a hardware keyboard; latched
    /// modifiers are added.
    case keyPressed(code: String, mods: IPC.TerminalKeyModifiers)
    /// Events sent exactly as given (shortcut panel, paste).
    case eventsRequested([IPC.TerminalInputEvent])
    /// A swipe over a full-screen program crossed `rows` rows, positive
    /// toward earlier content; `wheel` is one wheel report for that
    /// direction when the program tracks the mouse.
    case programScrolled(rows: Int, wheel: String?)
    case programScrollPaceElapsed
    /// A scroll call was answered; with the failure when it failed.
    case programScrollSent(RemoteFailure?)
    case modifierTapped(ModifierLatch.Modifier)
    case composeSubmitted(pressEnter: Bool)
    case flush
    case sendFinished(Result<IPC.TerminalSendEventsResult, RemoteFailure>)
    case toastExpired

    case openOnMacTapped
    /// New tab in the same worktree, starting in `cwd` (the current pane's).
    case newTabTapped(cwd: String?)
    case splitTapped(SplitDirection)
    case renameTabSubmitted(String)
    case closePaneConfirmed
    case closeTabConfirmed
    case managementFinished(Result<Management, RemoteFailure>)
    case navigationHandled
  }

  nonisolated enum CancelID: Hashable, Sendable {
    case stream(UUID)
    case retry(UUID)
    case flush(UUID)
    case send(UUID)
    case programScroll(UUID)
    case programScrollPace(UUID)
    case toast(UUID)
    case seatWait(UUID)
    case seatSize(UUID)
    case takeOver(UUID)
    case seatSizePending(UUID)
  }

  /// How long typed keys wait to share one `terminal.sendEvents` call.
  nonisolated static let flushDelay: Duration = .milliseconds(8)
  /// The least time between two scroll calls: one per frame of a 60 Hz
  /// display, which is as often as the program's redraw can be seen.
  nonisolated static let programScrollPace: Duration = .milliseconds(16)
  /// Scroll calls sent before the Mac answered the first of them. Enough
  /// to keep the pace over a relayed connection, and few enough that a
  /// stalled one holds back the rest.
  nonisolated static let maxProgramScrollsInFlight = 4
  nonisolated static let toastDuration: Duration = .milliseconds(2500)
  /// Stream attempts retried before the pane shows as failed.
  nonisolated static let maxAttachRetries = 3
  /// Lets a TUI take a pasted block before its Enter.
  nonisolated static let pasteSettleMillis = 30
  /// How long attaching waits for the screen to report its grid.
  nonisolated static let seatWait: Duration = .milliseconds(500)
  /// A grid change (rotation, keyboard) settles before the pane resizes.
  nonisolated static let seatSizeSettle: Duration = .milliseconds(250)
  /// How long a take-over waits for the pane to take this device's size
  /// before the notice says the Mac kept it.
  nonisolated static let takeOverTimeout: Duration = .seconds(3)
  /// How long the pane has to follow this device's new grid before a
  /// grid that still differs reads as the Mac having taken the pane.
  nonisolated static let seatSizePendingTimeout: Duration = .seconds(2)

  nonisolated static func retryDelay(afterFailures failures: Int) -> Duration {
    .milliseconds(500) * (1 << min(max(failures - 1, 0), 4))
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.continuousClock) var clock
  @Dependency(\.date.now) var now

  var body: some Reducer<State, Action> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .task:
        guard !state.isAttached, !state.isWaitingForSeat else { return .none }
        guard state.wantsSeat, state.seat == nil, state.isConnected else { return attach(&state) }
        state.isWaitingForSeat = true
        return .run { [clock] send in
          try await clock.sleep(for: Self.seatWait)
          await send(.seatWaitExpired)
        }
        .cancellable(id: CancelID.seatWait(state.instance), cancelInFlight: true)

      case .seatWaitExpired:
        guard state.isWaitingForSeat else { return .none }
        state.isWaitingForSeat = false
        return attach(&state)

      case .seatSupportChanged(let supports):
        state.supportsSeats = supports
        return .none

      case .seatSizeChanged(let size):
        guard size != state.seat else { return .none }
        let wasFitted = state.isFittedToDevice
        state.seat = size
        if state.isWaitingForSeat {
          state.isWaitingForSeat = false
          return .merge(.cancel(id: CancelID.seatWait(state.instance)), attach(&state))
        }
        guard state.isAttached, state.typesThroughSeat else { return .none }
        // The grid came after the stream opened without a seat: open it
        // again with one.
        if !state.isAttachedWithSeat, state.isConnected { return attach(&state) }
        if wasFitted { state.isSeatSizePending = true }
        return .run { [clock] send in
          try await clock.sleep(for: Self.seatSizeSettle)
          await send(.seatSizeSettled)
        }
        .cancellable(id: CancelID.seatSize(state.instance), cancelInFlight: true)

      case .seatSizeSettled:
        guard let seat = state.seat, state.isAttached, state.typesThroughSeat, state.isConnected else {
          state.isSeatSizePending = false
          return .none
        }
        let setSeatSize = remoteClient.setSeatSize
        let paneID = state.paneID
        let call: Effect<Action> = .run { _ in
          try await setSeatSize(paneID, IPC.TerminalGridSize(cols: seat.cols, rows: seat.rows))
        } catch: { error, send in
          await send(.seatCallFailed(RemoteFailure(error)))
        }
        // The size may already be the pane's: back at the grid it has.
        if state.grid == seat { state.isSeatSizePending = false }
        guard state.isSeatSizePending else { return call }
        return .merge(
          call,
          .run { [clock] send in
            try await clock.sleep(for: Self.seatSizePendingTimeout)
            await send(.seatSizePendingExpired)
          }
          .cancellable(id: CancelID.seatSizePending(state.instance), cancelInFlight: true)
        )

      case .seatSizePendingExpired:
        state.isSeatSizePending = false
        return .none

      case .fitToDeviceTapped, .giveSizeBackTapped:
        guard state.typesThroughSeat, state.isConnected else { return .none }
        let claim = action == .fitToDeviceTapped
        let claimSize = remoteClient.claimSize
        let paneID = state.paneID
        let call: Effect<Action> = .run { _ in
          try await claimSize(paneID, claim)
        } catch: { error, send in
          await send(.seatCallFailed(RemoteFailure(error)))
        }
        guard claim else {
          state.isTakingOver = false
          state.isSeatSizePending = false
          return .merge(
            .cancel(id: CancelID.takeOver(state.instance)), .cancel(id: CancelID.seatSizePending(state.instance)), call)
        }
        // The notice shows progress until the pane's grid is this
        // device's; an old daemon ignores the claim, so the wait is bounded.
        state.isTakingOver = true
        return .merge(
          call,
          .run { [clock] send in
            try await clock.sleep(for: Self.takeOverTimeout)
            await send(.takeOverExpired)
          }
          .cancellable(id: CancelID.takeOver(state.instance), cancelInFlight: true)
        )

      case .takeOverExpired:
        guard state.isTakingOver else { return .none }
        state.isTakingOver = false
        return showToast("Your Mac kept the pane. Typing here takes it over too.", &state)

      case .movedToBackground:
        // Hand the pane back at once rather than when the connection
        // finally drops; typing again takes it back.
        guard state.holdsPaneSize, state.isAttachedWithSeat, state.isConnected else { return .none }
        return .send(.giveSizeBackTapped)

      case .seatCallFailed(let failure):
        if failure.kind == .unsupported { state.isSeatUnavailable = true }
        state.isTakingOver = false
        state.isSeatSizePending = false
        return .merge(
          .cancel(id: CancelID.takeOver(state.instance)), .cancel(id: CancelID.seatSizePending(state.instance)))

      case .seatInputFailed(let batch, let failure):
        state.isSending = false
        guard failure.kind == .unsupported, !state.isSeatUnavailable else {
          return .send(.sendFinished(.failure(failure)))
        }
        // The Mac had no seat for this pane (an older daemon, say): send the
        // same keys the old way, once, at once.
        state.isSeatUnavailable = true
        // Wheel reports are escape sequences typed as text; the Mac's
        // surface would strip the escape and type the rest.
        let retried = batch.filter { event in
          if case .text(let text) = event { return !text.hasPrefix("\u{1B}") }
          return true
        }
        state.outbox.insert(contentsOf: retried, at: 0)
        return .send(.flush)

      case .connectionChanged(let isConnected):
        guard isConnected != state.isConnected else { return .none }
        state.isConnected = isConnected
        if isConnected {
          state.attachFailures = 0
          return attach(&state)
        }
        state.isAttached = false
        // Never replay keys typed before the drop.
        state.outbox.removeAll()
        state.isFlushScheduled = false
        state.isSending = false
        state.programScroll.clear()
        state.isProgramScrollPaced = false
        state.programScrollsInFlight = 0
        state.modifiers.clear()
        state.isTakingOver = false
        state.isSeatSizePending = false
        if let pending = state.composePending, state.composeDraft.isEmpty { state.composeDraft = pending }
        state.composePending = nil
        if state.phase == .live || state.phase == .connecting, state.grid != nil { state.phase = .reconnecting }
        return .merge(
          .cancel(id: CancelID.stream(state.instance)),
          .cancel(id: CancelID.retry(state.instance)),
          .cancel(id: CancelID.flush(state.instance)),
          .cancel(id: CancelID.send(state.instance)),
          .cancel(id: CancelID.programScroll(state.instance)),
          .cancel(id: CancelID.programScrollPace(state.instance)),
          .cancel(id: CancelID.takeOver(state.instance)),
          .cancel(id: CancelID.seatSizePending(state.instance))
        )

      case .permissionChanged(let permission):
        state.permission = permission
        if permission != .interactive { state.outbox.removeAll() }
        return .none

      case .locationChanged(let location):
        state.location = location
        return .none

      case .frameReceived(let frame):
        return apply(frame, to: &state)

      case .streamEnded(let failure):
        state.isAttached = false
        if case .exited = state.phase { return .none }
        guard state.isConnected else { return .none }
        state.attachFailures += 1
        if state.attachFailures > Self.maxAttachRetries {
          state.phase = .failed(failure?.message ?? "The terminal stream keeps ending.")
          return .none
        }
        if state.grid != nil { state.phase = .reconnecting }
        let delay = Self.retryDelay(afterFailures: state.attachFailures)
        return .run { [clock] send in
          try await clock.sleep(for: delay)
          await send(.retryAttach)
        }
        .cancellable(id: CancelID.retry(state.instance), cancelInFlight: true)

      case .retryAttach:
        if case .failed = state.phase { state.attachFailures = 0 }
        return attach(&state)

      case .textTyped(let text):
        guard state.canSendInput, !text.isEmpty else { return .none }
        if state.modifiers.isActive, text.count == 1, let character = text.first,
          let event = TerminalKeyMap.event(for: character, mods: state.modifiers.modifiers)
        {
          state.modifiers.consume()
          return enqueue([event], &state)
        }
        return enqueue(Self.events(forTyped: text), &state)

      case .keyPressed(let code, var mods):
        guard state.canSendInput else { return .none }
        let latched = state.modifiers.modifiers
        mods.ctrl = mods.ctrl || latched.ctrl
        mods.alt = mods.alt || latched.alt
        state.modifiers.consume()
        return enqueue([.key(code: code, text: nil, mods: mods)], &state)

      case .eventsRequested(let events):
        guard state.canSendInput, !events.isEmpty else { return .none }
        return enqueue(events, &state)

      case .programScrolled(let rows, let wheel):
        guard state.canSendInput else { return .none }
        // A wheel report is raw bytes, which only a seat types; through the
        // Mac's surface the swipe is arrow keys.
        if state.typesThroughSeat, let wheel {
          state.programScroll.add(rows: rows, wheel: wheel)
          return sendProgramScroll(&state)
        }
        let events = TerminalProgramScroll.events(rows: rows, wheel: nil)
        guard !events.isEmpty else { return .none }
        return enqueue(events, &state)

      case .programScrollPaceElapsed:
        state.isProgramScrollPaced = false
        return sendProgramScroll(&state)

      case .programScrollSent(let failure):
        state.programScrollsInFlight = max(0, state.programScrollsInFlight - 1)
        guard let failure else { return sendProgramScroll(&state) }
        // A swipe is not worth a toast, and its rows are not worth sending
        // late. Without a seat the next swipe is arrow keys.
        state.programScroll.clear()
        if failure.kind == .unsupported { state.isSeatUnavailable = true }
        return .none

      case .modifierTapped(let modifier):
        guard state.canSendInput else { return .none }
        state.modifiers.tap(modifier, at: now)
        return .none

      case .composeSubmitted(let pressEnter):
        let text = state.composeDraft
        guard state.canSendInput, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          return .none
        }
        state.composeDraft = ""
        state.composePending = text
        return enqueue(Self.composeEvents(text, pressEnter: pressEnter), &state)

      case .flush:
        state.isFlushScheduled = false
        guard !state.isSending, !state.outbox.isEmpty, state.canSendInput else { return .none }
        let batch = Self.takeBatch(from: &state.outbox)
        state.isSending = true
        let paneID = state.paneID
        if state.typesThroughSeat {
          return typeThroughSeat(batch, paneID: paneID, modes: state.screen.keyModes, instance: state.instance)
        }
        let sendEvents = remoteClient.sendEvents
        return .run { send in
          let result = try await sendEvents(paneID, batch)
          await send(.sendFinished(.success(result)))
        } catch: { error, send in
          await send(.sendFinished(.failure(RemoteFailure(error))))
        }
        .cancellable(id: CancelID.send(state.instance))

      case .sendFinished(.success(let result)):
        state.isSending = false
        if state.outbox.isEmpty { state.composePending = nil }
        if result.delivered > 0, state.notice == .paneNotOpenOnMac { state.notice = nil }
        var effects: [Effect<Action>] = []
        if let message = Self.message(forRejections: result.rejected) {
          effects.append(showToast(message, &state))
        }
        if !state.outbox.isEmpty { effects.append(.send(.flush)) }
        return .merge(effects)

      case .sendFinished(.failure(let failure)):
        state.isSending = false
        state.outbox.removeAll()
        if let pending = state.composePending, state.composeDraft.isEmpty { state.composeDraft = pending }
        state.composePending = nil
        switch failure.kind {
        case .unsupported:
          state.notice = .paneNotOpenOnMac
          return .none
        case .forbidden:
          // The Mac downgraded this device since the handshake.
          state.permission = .readOnly
          return showToast("This device is read-only now.", &state)
        default:
          return showToast("Couldn't send: \(failure.message)", &state)
        }

      case .toastExpired:
        state.toast = nil
        return .none

      case .openOnMacTapped:
        guard let tabID = state.location?.tabID else { return .none }
        let activate = remoteClient.activateTab
        return manage(&state) {
          try await activate(tabID)
          return .openedOnMac
        }

      case .newTabTapped(let cwd):
        guard let location = state.location else { return .none }
        let createTab = remoteClient.createTab
        return manage(&state) { .paneCreated(paneID: try await createTab(location, cwd)) }

      case .splitTapped(let direction):
        guard let location = state.location else { return .none }
        let splitPane = remoteClient.splitPane
        return manage(&state) { .paneCreated(paneID: try await splitPane(location, direction)) }

      case .renameTabSubmitted(let name):
        guard let location = state.location else { return .none }
        let renameTab = remoteClient.renameTab
        return manage(&state) {
          try await renameTab(location, name)
          return .tabRenamed
        }

      case .closePaneConfirmed:
        guard let location = state.location else { return .none }
        let closePane = remoteClient.closePane
        return manage(&state) {
          try await closePane(location)
          return .paneClosed
        }

      case .closeTabConfirmed:
        guard let location = state.location else { return .none }
        let closeTab = remoteClient.closeTab
        return manage(&state) {
          try await closeTab(location)
          return .tabClosed
        }

      case .managementFinished(.success(let outcome)):
        state.isManaging = false
        switch outcome {
        case .paneCreated(let paneID):
          state.navigation = .showPane(paneID)
          return .none
        case .paneClosed, .tabClosed:
          state.navigation = .paneClosed
          return .none
        case .openedOnMac:
          // The surface appears once the Mac lays the tab out; the next
          // key will tell. Clearing now lets the user try at once.
          state.notice = nil
          return .none
        case .tabRenamed:
          return .none
        }

      case .managementFinished(.failure(let failure)):
        state.isManaging = false
        return showToast(failure.message, &state)

      case .navigationHandled:
        state.navigation = nil
        return .none
      }
    }
  }

  // MARK: - Stream

  private func attach(_ state: inout State) -> Effect<Action> {
    guard state.isConnected else { return .none }
    if case .exited = state.phase { return .none }
    state.isAttached = true
    // A stream that dropped while the pane was this device's takes it
    // straight back: the user was typing here.
    let reclaims = state.holdsPaneSize
    state.isSeatSizePending = false
    state.hasHeldPaneSize = reclaims
    if state.grid == nil {
      state.phase = .connecting
    } else if state.phase != .live {
      state.phase = .reconnecting
    }
    let attachStream = remoteClient.attachStream
    let paneID = state.paneID
    let seat = state.typesThroughSeat ? state.seat.map { IPC.TerminalGridSize(cols: $0.cols, rows: $0.rows) } : nil
    state.isAttachedWithSeat = seat != nil
    let claim: IPC.TerminalSizeClaim? = seat == nil ? nil : reclaims ? .now : .auto
    return .run { send in
      let frames = try await attachStream(paneID, seat, claim)
      for try await frame in frames {
        await send(.frameReceived(frame))
      }
      await send(.streamEnded(nil))
    } catch: { error, send in
      await send(.streamEnded(RemoteFailure(error)))
    }
    .cancellable(id: CancelID.stream(state.instance), cancelInFlight: true)
  }

  private func apply(_ frame: IPC.TerminalStreamFrame, to state: inout State) -> Effect<Action> {
    switch frame.payload {
    case .theme(let theme):
      // Not bound to an epoch: the colours hold across resyncs.
      state.screen.adoptTheme(theme)
    case .reset(let cols, let rows, let fidelity):
      state.epoch = frame.epoch
      state.grid = Grid(cols: cols, rows: rows)
      state.fidelity = fidelity
      state.attachFailures = 0
      if case .exited = state.phase {} else { state.phase = .live }
      state.screen.reset(cols: cols, rows: rows)
      return sizeSettled(&state)
    case .output(let data):
      guard frame.epoch == state.epoch else { return .none }
      state.screen.feed(data)
    case .resized(let cols, let rows):
      guard frame.epoch == state.epoch else { return .none }
      state.grid = Grid(cols: cols, rows: rows)
      state.screen.resize(cols: cols, rows: rows)
      return sizeSettled(&state)
    case .exited(let reason, _):
      state.phase = .exited(reason: reason)
      state.outbox.removeAll()
      state.modifiers.clear()
      return .merge(.cancel(id: CancelID.flush(state.instance)), .cancel(id: CancelID.retry(state.instance)))
    case .heartbeat, .unknown:
      break
    }
    return .none
  }

  /// A take-over, or a change of this device's grid, is done once the
  /// pane's grid is this device's.
  private func sizeSettled(_ state: inout State) -> Effect<Action> {
    guard state.isFittedToDevice else { return .none }
    state.hasHeldPaneSize = true
    var effects: [Effect<Action>] = []
    if state.isTakingOver {
      state.isTakingOver = false
      effects.append(.cancel(id: CancelID.takeOver(state.instance)))
    }
    if state.isSeatSizePending {
      state.isSeatSizePending = false
      effects.append(.cancel(id: CancelID.seatSizePending(state.instance)))
    }
    return .merge(effects)
  }

  // MARK: - Input

  /// A batch typed through the seat: encoded here, pauses kept, one call
  /// per run of bytes.
  private func typeThroughSeat(
    _ batch: [IPC.TerminalInputEvent], paneID: String, modes: TerminalKeyEncoder.Modes, instance: UUID
  ) -> Effect<Action> {
    let (chunks, dropped) = TerminalKeyEncoder.encode(batch, modes: modes)
    let typeBytes = remoteClient.typeBytes
    return .run { [clock] send in
      for chunk in chunks {
        switch chunk {
        case .bytes(let bytes): try await typeBytes(paneID, bytes)
        case .delay(let millis): try await clock.sleep(for: .milliseconds(millis))
        }
      }
      let rejected = Array(
        repeating: IPC.TerminalInputRejection(index: 0, reason: IPC.TerminalInputRejection.Reason.unknownKey),
        count: dropped)
      let result = IPC.TerminalSendEventsResult(delivered: batch.count - dropped, rejected: rejected)
      await send(.sendFinished(.success(result)))
    } catch: { error, send in
      await send(.seatInputFailed(batch, RemoteFailure(error)))
    }
    .cancellable(id: CancelID.send(instance))
  }

  /// Types the waiting wheel reports, at most once per `programScrollPace`
  /// and without waiting for the Mac's answer to the call before.
  ///
  /// Keys wait for that answer, which keeps them in order. A swipe sends
  /// many calls a second, and waiting made their pace the connection's
  /// round trip: through the relay the program scrolled a few times a
  /// second, several rows at a jump. Wheel reports need no order (see
  /// `TerminalProgramScroll.Pending`), so they leave at the finger's pace
  /// and only the delay is the connection's.
  private func sendProgramScroll(_ state: inout State) -> Effect<Action> {
    guard state.canSendInput else {
      state.programScroll.clear()
      return .none
    }
    guard !state.isProgramScrollPaced, state.programScrollsInFlight < Self.maxProgramScrollsInFlight,
      case let rows = state.programScroll.rows, let reports = state.programScroll.take()
    else { return .none }
    state.isProgramScrollPaced = true
    state.programScrollsInFlight += 1
    let stamp = TerminalScrollProbe.shared.sent(rows: rows)
    let typeBytes = remoteClient.typeBytes
    let paneID = state.paneID
    return .merge(
      .run { [clock] send in
        try await clock.sleep(for: Self.programScrollPace)
        await send(.programScrollPaceElapsed)
      }
      .cancellable(id: CancelID.programScrollPace(state.instance), cancelInFlight: true),
      .run { send in
        try await typeBytes(paneID, Data(reports.utf8))
        TerminalScrollProbe.shared.answered(stamp, failed: false)
        await send(.programScrollSent(nil))
      } catch: { error, send in
        TerminalScrollProbe.shared.answered(stamp, failed: true)
        await send(.programScrollSent(RemoteFailure(error)))
      }
      .cancellable(id: CancelID.programScroll(state.instance))
    )
  }

  private func enqueue(_ events: [IPC.TerminalInputEvent], _ state: inout State) -> Effect<Action> {
    state.outbox.append(contentsOf: events)
    guard !state.isFlushScheduled, !state.isSending else { return .none }
    state.isFlushScheduled = true
    return .run { [clock] send in
      try await clock.sleep(for: Self.flushDelay)
      await send(.flush)
    }
    .cancellable(id: CancelID.flush(state.instance), cancelInFlight: true)
  }

  /// Typed text as events: a lone line break or tab is its key, so the
  /// pane's key modes shape it; anything else is committed text.
  nonisolated static func events(forTyped text: String) -> [IPC.TerminalInputEvent] {
    switch text {
    case "\n", "\r", "\r\n": return [.press("Enter")]
    case "\t": return [.press("Tab")]
    default: return [.text(text)]
    }
  }

  /// The compose card's send: pasted as one block (bracketed paste keeps a
  /// multi-line prompt from submitting line by line), a short settle, then
  /// Enter — or just the paste, to insert without submitting.
  nonisolated static func composeEvents(_ text: String, pressEnter: Bool) -> [IPC.TerminalInputEvent] {
    guard pressEnter else { return [.paste(text)] }
    return [.paste(text), .delay(millis: pasteSettleMillis), .press("Enter")]
  }

  /// The next batch within the per-call limits of `terminal.sendEvents`.
  nonisolated static func takeBatch(from outbox: inout [IPC.TerminalInputEvent]) -> [IPC.TerminalInputEvent] {
    var count = 0
    var delay = 0
    for event in outbox {
      if count == IPC.TerminalSendEventsRequest.maxEvents { break }
      if case .delay(let millis) = event {
        if delay + millis > IPC.TerminalSendEventsRequest.maxTotalDelayMillis, count > 0 { break }
        delay += millis
      }
      count += 1
    }
    let batch = Array(outbox.prefix(count))
    outbox.removeFirst(count)
    return batch
  }

  nonisolated static func message(forRejections rejections: [IPC.TerminalInputRejection]) -> String? {
    guard let first = rejections.first else { return nil }
    typealias Reason = IPC.TerminalInputRejection.Reason
    switch first.reason {
    case Reason.binding: return "That key is a shortcut on your Mac, so it wasn't sent."
    case Reason.paneGone: return "The pane closed on your Mac."
    case Reason.tooLarge: return "That text is too long to send at once."
    case Reason.unknownKey, Reason.unknownEvent: return "Your Mac doesn't know that key."
    default: return "Some keys weren't sent."
    }
  }

  private func showToast(_ message: String, _ state: inout State) -> Effect<Action> {
    state.toast = message
    return .run { [clock] send in
      try await clock.sleep(for: Self.toastDuration)
      await send(.toastExpired)
    }
    .cancellable(id: CancelID.toast(state.instance), cancelInFlight: true)
  }

  private func manage(
    _ state: inout State, _ operation: @escaping @Sendable () async throws -> Management
  ) -> Effect<Action> {
    guard state.isInteractive, state.isConnected, !state.isManaging else { return .none }
    state.isManaging = true
    return .run { send in
      await send(.managementFinished(.success(try await operation())))
    } catch: { error, send in
      await send(.managementFinished(.failure(RemoteFailure(error))))
    }
  }
}
