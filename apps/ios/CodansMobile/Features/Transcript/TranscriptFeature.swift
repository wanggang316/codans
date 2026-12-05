import CodansCore
import CodansIPC
import ComposableArchitecture
import Foundation

/// One pane's agent conversation as a chat: the rows of
/// `agent.attachTranscript`, read by the Mac from the agent's own session
/// record. Read-only: what the user sends goes the terminal's way, and
/// comes back here once the agent has recorded it.
///
/// A `reset` replaces everything shown (the first frame, a new session
/// after `/clear`, the record becoming readable or not); an `append` adds
/// rows. When the stream drops the rows stay, and the next stream starts
/// again from a `reset`. A pane with no conversation to show (`offersChat`
/// false) is shown as its terminal.
@Reducer
struct TranscriptFeature {
  @ObservableState
  struct State: Equatable {
    let paneID: String
    var isConnected: Bool
    var phase: Phase = .connecting
    /// Oldest first.
    var items: [AgentTranscriptItem] = []
    var sessionID: String?
    /// Where the page before `items` ends; nil at the top of the record.
    var olderCursor: Int?
    var isLoadingOlder = false
    /// Stream attempts that ended without a frame, since the last frame.
    var attachFailures = 0
    /// Whether a stream is open or opening.
    var isAttached = false
    /// Scopes this store's effects, so two stores of one pane (two
    /// scenes) do not cancel each other's.
    let instance: UUID

    init(paneID: String, isConnected: Bool, instance: UUID = UUID()) {
      self.paneID = paneID
      self.isConnected = isConnected
      self.instance = instance
    }

    /// Whether there is, or may soon be, a conversation to show.
    var offersChat: Bool {
      switch phase {
      case .connecting, .ready, .waiting: return true
      case .unavailable, .failed: return false
      }
    }
  }

  nonisolated enum Phase: Equatable, Sendable {
    /// No frame yet.
    case connecting
    case ready
    /// The agent runs but has recorded nothing: no prompt was sent yet.
    case waiting
    /// The Mac has no conversation for this pane.
    case unavailable(reason: String?)
    /// The stream keeps ending.
    case failed
  }

  enum Action {
    case task
    case connectionChanged(Bool)
    case frameReceived(IPC.AgentTranscriptFrame)
    case streamEnded
    case retryAttach
    case loadOlderTapped
    case olderLoaded(sessionID: String?, Result<IPC.AgentTranscriptSnapshot, RemoteFailure>)
  }

  nonisolated enum CancelID: Hashable, Sendable {
    case stream(UUID)
    case retry(UUID)
    case older(UUID)
  }

  /// Stream attempts retried before the pane falls back to its terminal.
  nonisolated static let maxAttachRetries = 4

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.continuousClock) var clock

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .task:
        guard !state.isAttached else { return .none }
        return attach(&state)

      case .connectionChanged(let connected):
        state.isConnected = connected
        if connected {
          guard !state.isAttached else { return .none }
          state.attachFailures = 0
          if state.phase == .failed { state.phase = .connecting }
          return attach(&state)
        }
        state.isAttached = false
        state.isLoadingOlder = false
        return .merge(
          .cancel(id: CancelID.stream(state.instance)), .cancel(id: CancelID.retry(state.instance)),
          .cancel(id: CancelID.older(state.instance)))

      case .frameReceived(let frame):
        state.attachFailures = 0
        switch frame.payload {
        case .reset(let snapshot):
          state.items = snapshot.items
          state.sessionID = snapshot.sessionID
          state.olderCursor = snapshot.olderCursor
          state.isLoadingOlder = false
          switch snapshot.state {
          case .ready: state.phase = .ready
          case .waiting: state.phase = .waiting
          case .unavailable: state.phase = .unavailable(reason: snapshot.reason)
          }
          // A page being read belongs to what was just replaced.
          return .cancel(id: CancelID.older(state.instance))
        case .append(let items):
          let known = Set(state.items.map(\.id))
          state.items.append(contentsOf: items.filter { !known.contains($0.id) })
          return .none
        case .heartbeat, .unknown:
          return .none
        }

      case .streamEnded:
        state.isAttached = false
        guard state.isConnected else { return .none }
        state.attachFailures += 1
        if state.attachFailures > Self.maxAttachRetries {
          state.phase = .failed
          return .none
        }
        let delay = TerminalStreamFeature.retryDelay(afterFailures: state.attachFailures)
        return .run { [clock] send in
          try await clock.sleep(for: delay)
          await send(.retryAttach)
        }
        .cancellable(id: CancelID.retry(state.instance), cancelInFlight: true)

      case .retryAttach:
        return attach(&state)

      case .loadOlderTapped:
        guard let cursor = state.olderCursor, !state.isLoadingOlder, state.isConnected else { return .none }
        state.isLoadingOlder = true
        let readTranscript = remoteClient.readTranscript
        let paneID = state.paneID
        let sessionID = state.sessionID
        return .run { send in
          let page = try await readTranscript(paneID, sessionID, cursor)
          await send(.olderLoaded(sessionID: sessionID, .success(page)))
        } catch: { error, send in
          await send(.olderLoaded(sessionID: sessionID, .failure(RemoteFailure(error))))
        }
        .cancellable(id: CancelID.older(state.instance), cancelInFlight: true)

      case .olderLoaded(let sessionID, let result):
        state.isLoadingOlder = false
        // A page of a session the pane has left: the stream's `reset`
        // replaces what is shown.
        guard sessionID == state.sessionID, case .success(let page) = result, page.state == .ready else {
          return .none
        }
        let known = Set(state.items.map(\.id))
        state.items.insert(contentsOf: page.items.filter { !known.contains($0.id) }, at: 0)
        state.olderCursor = page.olderCursor
        return .none
      }
    }
  }

  private func attach(_ state: inout State) -> Effect<Action> {
    guard state.isConnected else { return .none }
    state.isAttached = true
    let attachTranscript = remoteClient.attachTranscript
    let paneID = state.paneID
    return .run { send in
      let frames = try await attachTranscript(paneID)
      for try await frame in frames {
        await send(.frameReceived(frame))
      }
      await send(.streamEnded)
    } catch: { _, send in
      await send(.streamEnded)
    }
    .cancellable(id: CancelID.stream(state.instance), cancelInFlight: true)
  }
}

/// One `TranscriptFeature` store per agent pane on screen, per scene; a
/// pane that leaves the screen is dropped, which cancels its stream.
@MainActor
final class TranscriptStoreCache {
  private var stores: [String: StoreOf<TranscriptFeature>] = [:]

  func store(for paneID: String, isConnected: Bool) -> StoreOf<TranscriptFeature> {
    if let store = stores[paneID] { return store }
    let store = Store(initialState: TranscriptFeature.State(paneID: paneID, isConnected: isConnected)) {
      TranscriptFeature()
    } withDependencies: {
      #if DEBUG
        if DemoMode.isEnabled { DemoMode.apply(to: &$0) }
      #endif
    }
    stores[paneID] = store
    return store
  }

  var all: [StoreOf<TranscriptFeature>] { Array(stores.values) }

  func has(_ paneID: String) -> Bool { stores[paneID] != nil }

  func retain(only paneIDs: Set<String>) {
    stores = stores.filter { paneIDs.contains($0.key) }
  }
}
