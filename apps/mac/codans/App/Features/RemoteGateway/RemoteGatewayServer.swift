import CodansCore
import CodansIPC
import CodansRemote
import Foundation
import Network
import Observation
import os

/// The LAN listener the iOS companion connects to: TLS-PSK over TCP,
/// advertised over Bonjour, off unless the user turns it on.
///
/// Every authenticated connection is served by the same `SocketConnection`
/// / `MethodRouter` pair as the local Unix socket, tagged with a
/// `.remote` caller context so the router enforces the device's permission
/// tier. Network.framework gives the server no per-connection key lookup,
/// so the listener is built with every paired key and rebuilt whenever the
/// paired set changes; `RemoteHandshake` then binds the connection to one
/// device.
@MainActor
@Observable
final class RemoteGatewayServer {
  enum Status: Equatable {
    case off
    /// `CODANS_REMOTE_DISABLED=1` overrides the setting.
    case forcedOff
    /// Enabled, but nothing is paired, so there is nothing to listen for.
    case noDevices
    case starting
    case listening(port: UInt16)
    /// The listener cannot serve right now (no network, bind failure).
    case unavailable(String)
  }

  /// Where the listener binds. Tests use `.loopback` so they never listen
  /// on the LAN or advertise over Bonjour.
  enum Scope {
    case lan
    case loopback
  }

  /// Unauthenticated handshakes in flight at once; more are refused.
  static let maxPendingHandshakes = 8

  /// How long the listener outlives the last paired key when a connected
  /// device was just revoked. A phone learns it was removed only from
  /// handshake refusals; with the listener gone it would see a Mac that
  /// vanished from the network and keep looking for it instead of asking
  /// to pair again.
  static let defaultRevokedGracePeriod: Duration = .seconds(90)

  private(set) var status: Status = .off
  /// Devices with at least one live connection, for the device list.
  private(set) var connectedDeviceIDs: Set<UUID> = []
  let devices: PairedDeviceStore
  /// Bonjour service name, also written into pairing codes.
  let serviceName: String
  let channel: BuildChannel
  let isForcedOff: Bool
  /// The relay connection while access from outside the LAN is allowed.
  private(set) var relay: RelayConnector?
  /// Whether the gateway is keeping the Mac from idle sleep right now.
  private(set) var isKeepingAwake = false

  @ObservationIgnored private let router: MethodRouter
  @ObservationIgnored private let scope: Scope
  @ObservationIgnored private var isEnabled = false
  @ObservationIgnored private var isRelayAllowed = false
  @ObservationIgnored private var keepsAwake = false
  @ObservationIgnored private let sleepBlocker: SystemSleepBlocker
  @ObservationIgnored private let relaySecrets: RelaySecretStore
  @ObservationIgnored private let relayBaseURL: String
  @ObservationIgnored private var listener: NWListener?
  @ObservationIgnored private var listenerCredentials: Set<RemoteTLS.PSKCredential> = []
  @ObservationIgnored private var connections: [UUID: LiveConnection] = [:]
  @ObservationIgnored private var muxSessions: [UUID: LiveMuxSession] = [:]
  @ObservationIgnored private var pendingHandshakes = 0
  @ObservationIgnored private var expiryTask: Task<Void, Never>?
  @ObservationIgnored private let revokedGracePeriod: Duration
  /// Set while a revoked device may still be reconnecting; see
  /// `defaultRevokedGracePeriod`.
  @ObservationIgnored private var revokedGraceTask: Task<Void, Never>?
  /// The listener holds no paired key, only refuses handshakes.
  @ObservationIgnored private var isRefusingOnly = false
  @ObservationIgnored private let queue = DispatchQueue(label: "com.gumpw.codans.remote.gateway")
  @ObservationIgnored private let logger = Logger(subsystem: "com.gumpw.codans.remote", category: "gateway")

  private struct LiveConnection {
    let deviceID: UUID
    let task: Task<Void, Never>
    /// Closes what the connection reads and writes: its transport, or its
    /// channel of a multiplexed session.
    let close: @Sendable () -> Void
  }

  /// One multiplexed connection (D73): a device's whole session, whose
  /// channels are served as `LiveConnection`s.
  private struct LiveMuxSession {
    let deviceID: UUID
    let session: RemoteMuxSession
    let task: Task<Void, Never>
  }

  init(
    router: MethodRouter,
    devices: PairedDeviceStore,
    channel: BuildChannel = .current,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    hostName: String = RemoteGatewayServer.defaultHostName(),
    scope: Scope = .lan,
    revokedGracePeriod: Duration = RemoteGatewayServer.defaultRevokedGracePeriod,
    relaySecrets: RelaySecretStore = KeychainRelaySecretStore(),
    sleepBlocker: SystemSleepBlocker = .processActivity()
  ) {
    self.router = router
    self.scope = scope
    self.revokedGracePeriod = revokedGracePeriod
    self.devices = devices
    self.channel = channel
    self.isForcedOff = environment[CodansEnvironment.Key.remoteDisabled.rawValue] == "1"
    self.relaySecrets = relaySecrets
    self.sleepBlocker = sleepBlocker
    self.relayBaseURL =
      environment[CodansEnvironment.Key.relayURL.rawValue].flatMap { $0.isEmpty ? nil : $0 } ?? RemoteRelay.defaultURL
    self.serviceName = RemoteBonjour.serviceName(
      hostName: hostName, channel: channel.slug, releaseChannel: BuildChannel.release.slug)
    devices.onCredentialsChanged = { [weak self] in
      self?.reconcileListener()
      self?.reconcileRelay()
      self?.reconcileSleepBlocker()
    }
    devices.onRevoked = { [weak self] id in self?.deviceRevoked(id) }
    // The phone shows its input controls from the permission in its
    // handshake, so it reconnects to pick up a new one.
    devices.onPermissionChanged = { [weak self] id in self?.dropConnections(of: id) }
  }

  /// The port the listener is bound to, also while it only refuses; nil
  /// until it is ready.
  var listenerPort: NWEndpoint.Port? { listener?.port.flatMap { $0.rawValue == 0 ? nil : $0 } }

  static func defaultHostName() -> String {
    Host.current().localizedName ?? ProcessInfo.processInfo.hostName
  }

  /// Follows the Settings switch. Turning it off cancels the listener,
  /// withdraws the Bonjour advertisement and closes every remote
  /// connection.
  func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
    devices.pruneExpiredPending()
    reconcileListener()
    if !enabled || isForcedOff {
      closeAllConnections()
    }
    reconcileRelay()
    reconcileSleepBlocker()
  }

  /// Follows the "keep this Mac awake" switch. Only in effect while the
  /// gateway is enabled and a device is paired: with nobody to connect
  /// there is nothing to stay awake for.
  func setKeepsAwake(_ keepsAwake: Bool) {
    self.keepsAwake = keepsAwake
    reconcileSleepBlocker()
  }

  private func reconcileSleepBlocker() {
    let wanted = isEnabled && !isForcedOff && keepsAwake && !devices.credentials().isEmpty
    guard wanted != isKeepingAwake else { return }
    isKeepingAwake = wanted
    if wanted {
      sleepBlocker.begin()
    } else {
      sleepBlocker.end()
    }
    logger.info("keeping the Mac awake: \(wanted, privacy: .public)")
  }

  /// Follows the "access from outside this network" switch. Only in effect
  /// while the gateway itself is enabled.
  func setRelayAllowed(_ allowed: Bool) {
    let hadRelay = relayCoordinates
    isRelayAllowed = allowed
    reconcileRelay()
    // A phone learns the relay (or that it is gone) only at its handshake:
    // reconnect everyone, as for a permission change, so a phone connected
    // now leaves the house knowing the way back.
    if relayCoordinates != hadRelay {
      closeAllConnections()
    }
  }

  /// Where a phone can reach this Mac through the relay; nil unless the
  /// relay is allowed and running.
  var relayCoordinates: RemoteRelayCoordinates? { relay?.coordinates }

  private func reconcileRelay() {
    guard isEnabled, isRelayAllowed, !isForcedOff else {
      relay?.stop()
      relay = nil
      return
    }
    if relay == nil {
      let secret: Data
      do {
        secret = try relaySecrets.secretCreatingIfNeeded()
      } catch {
        logger.error("relay secret unavailable: \(String(describing: error), privacy: .public)")
        return
      }
      let connector = RelayConnector(
        baseURL: relayBaseURL, secret: secret, gatewayPort: { [weak self] in self?.listenerPort?.rawValue })
      relay = connector
      connector.start()
    }
    // Pending devices too: a phone may pair from outside the LAN.
    relay?.setTokenHashes(
      devices.credentials().map { RemoteRelay.hash(ofBearer: RemoteRelay.phoneToken(psk: $0.key)) })
  }

  // MARK: - Pairing

  /// Issues a pending device and returns the code the phone scans or
  /// pastes. The code stops working after `PairedDeviceStore.pendingLifetime`
  /// unless the phone connects first.
  func pairNewDevice(permission: IPC.RemotePermission = .readOnly) throws -> PairingPayload {
    let device = try devices.beginPairing(permission: permission)
    guard let payload = payload(for: device.id) else {
      devices.revoke(device.id)
      throw CocoaError(.keyValueValidation)
    }
    return payload
  }

  /// The pairing code for a device still holding a key.
  func payload(for id: UUID) -> PairingPayload? {
    guard let key = devices.key(for: id) else { return nil }
    return PairingPayload(
      serviceName: serviceName, deviceID: id, pskIdentity: id.uuidString, psk: key, channel: channel.slug,
      relay: relayCoordinates)
  }

  // MARK: - Listener

  private func reconcileListener() {
    scheduleExpiry()
    guard isEnabled, !isForcedOff else {
      stopListener()
      status = isForcedOff && isEnabled ? .forcedOff : .off
      return
    }
    let credentials = Set(devices.credentials())
    guard !credentials.isEmpty else {
      if revokedGraceTask != nil {
        // Keep answering, with a key no device holds, so every handshake
        // is refused the way a revoked phone expects.
        if listener == nil || !isRefusingOnly {
          stopListener()
          startListener([Self.unheldCredential()], refusingOnly: true)
        }
      } else {
        stopListener()
      }
      status = .noDevices
      return
    }
    if listener != nil, !isRefusingOnly, credentials == listenerCredentials { return }
    stopListener()
    startListener(credentials)
  }

  /// A random key that was never handed to any device.
  private static func unheldCredential() -> RemoteTLS.PSKCredential {
    RemoteTLS.PSKCredential(
      identity: UUID().uuidString, key: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
  }

  private func startListener(_ credentials: Set<RemoteTLS.PSKCredential>, refusingOnly: Bool = false) {
    let parameters = RemoteTLS.serverParameters(credentials: Array(credentials))
    if scope == .loopback {
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    }
    let listener: NWListener
    do {
      listener = try NWListener(using: parameters)
    } catch {
      status = .unavailable(String(describing: error))
      logger.error("listener create failed: \(String(describing: error), privacy: .public)")
      return
    }
    switch scope {
    case .lan:
      listener.service = NWListener.Service(
        name: serviceName,
        type: RemoteBonjour.serviceType,
        domain: nil,
        txtRecord: RemoteBonjour.txtRecord(
          channel: channel.slug, protocolMajor: RemoteRPCClient.supportedProtocolMajor)
      )
    case .loopback:
      break
    }
    let keys = Dictionary(credentials.map { ($0.identity, $0.key) }, uniquingKeysWith: { first, _ in first })
    // Network.framework calls these on `queue`; `@Sendable` keeps them
    // from being inferred MainActor-isolated, which would trap there.
    listener.newConnectionHandler = { @Sendable [weak self] connection in
      Task { @MainActor [weak self] in
        guard let self else {
          connection.cancel()
          return
        }
        self.accept(connection, keys: keys)
      }
    }
    listener.stateUpdateHandler = { @Sendable [weak self, weak listener] state in
      Task { @MainActor [weak self] in
        guard let self, let listener, listener === self.listener else { return }
        self.listenerStateChanged(state, port: listener.port)
      }
    }
    self.listener = listener
    listenerCredentials = credentials
    isRefusingOnly = refusingOnly
    if !refusingOnly { status = .starting }
    listener.start(queue: queue)
    logger.info("listener starting with \(credentials.count, privacy: .public) paired key(s)")
  }

  private func listenerStateChanged(_ state: NWListener.State, port: NWEndpoint.Port?) {
    switch state {
    case .ready:
      if !isRefusingOnly { status = .listening(port: port?.rawValue ?? 0) }
      logger.info("listening on port \(port?.rawValue ?? 0, privacy: .public) as \(self.serviceName, privacy: .public)")
    case .waiting(let error):
      status = .unavailable(error.localizedDescription)
      logger.error("listener waiting: \(String(describing: error), privacy: .public)")
    case .failed(let error):
      status = .unavailable(error.localizedDescription)
      logger.error("listener failed: \(String(describing: error), privacy: .public)")
      stopListener()
    case .setup, .cancelled:
      break
    @unknown default:
      break
    }
  }

  private func stopListener() {
    listener?.stateUpdateHandler = nil
    listener?.newConnectionHandler = nil
    listener?.cancel()
    listener = nil
    listenerCredentials = []
    isRefusingOnly = false
  }

  // MARK: - Connections

  private func accept(_ connection: NWConnection, keys: [String: Data]) {
    guard listener != nil, pendingHandshakes < Self.maxPendingHandshakes else {
      logger.notice("refused connection: gateway stopped or too many pending handshakes")
      connection.cancel()
      return
    }
    pendingHandshakes += 1
    Task { [weak self] in
      let outcome: Result<RemoteHandshake.Accepted, Error>
      do {
        outcome = .success(try await RemoteHandshake.accept(connection) { keys[$0] })
      } catch {
        outcome = .failure(error)
      }
      self?.handshakeFinished(outcome)
    }
  }

  private func handshakeFinished(_ outcome: Result<RemoteHandshake.Accepted, Error>) {
    pendingHandshakes -= 1
    let accepted: RemoteHandshake.Accepted
    switch outcome {
    case .success(let value):
      accepted = value
    case .failure(let error):
      logger.notice("handshake rejected: \(String(describing: error), privacy: .public)")
      return
    }
    // Re-check against the store: the device may have been revoked, its
    // pairing code may have expired (the listener still holds that key
    // until the next rebuild), or the gateway turned off, while the
    // handshake was in flight.
    guard isEnabled, !isForcedOff, let deviceID = UUID(uuidString: accepted.identity),
      let device = devices.device(deviceID), !devices.isExpired(device)
    else {
      devices.pruneExpiredPending()
      logger.notice("handshake for \(accepted.identity, privacy: .public) no longer authorized")
      accepted.transport.close()
      return
    }
    devices.recordConnection(deviceID)
    let transport = accepted.transport
    if accepted.offersMux {
      serveMux(transport, deviceID: deviceID)
    } else {
      serve(
        reader: transport.makeReader(), write: { try await transport.write($0) }, close: { transport.close() },
        deviceID: deviceID)
    }
  }

  /// Serves a connection whose client offered the mux: answers with the
  /// accept frame, then serves every channel the client opens exactly like
  /// a connection of its own.
  private func serveMux(_ transport: NWFrameTransport, deviceID: UUID) {
    let sessionID = UUID()
    let session = RemoteMuxSession(
      role: .server,
      reader: transport.makeReader(),
      write: { try await transport.write($0) },
      close: { transport.close() }
    )
    let task = Task { [weak self] in
      do {
        try await transport.writeFrame(JSONEncoder().encode(RemoteMux.Accept()))
      } catch {
        transport.close()
        self?.muxSessionEnded(sessionID)
        return
      }
      let runner = Task { await session.run() }
      for await channel in session.incoming {
        self?.serve(
          reader: channel.makeReader(), write: { try await channel.write($0) }, close: { channel.close() },
          deviceID: deviceID)
      }
      await runner.value
      self?.muxSessionEnded(sessionID)
    }
    muxSessions[sessionID] = LiveMuxSession(deviceID: deviceID, session: session, task: task)
    connectedDeviceIDs.insert(deviceID)
    logger.info("device \(deviceID.uuidString, privacy: .public) connected (multiplexed)")
  }

  private func muxSessionEnded(_ sessionID: UUID) {
    guard let ended = muxSessions.removeValue(forKey: sessionID) else { return }
    refreshConnectedDevices()
    logger.info("device \(ended.deviceID.uuidString, privacy: .public) disconnected (multiplexed)")
  }

  private func closeMuxSession(_ sessionID: UUID) {
    guard let live = muxSessions.removeValue(forKey: sessionID) else { return }
    let session = live.session
    // After the channels' serve tasks, cancelled by the caller, had a
    // moment to write their final frames.
    Task.detached {
      try? await Task.sleep(for: .seconds(1))
      await session.close()
    }
    refreshConnectedDevices()
  }

  private func closeAllConnections() {
    for id in Array(connections.keys) { closeConnection(id) }
    for id in Array(muxSessions.keys) { closeMuxSession(id) }
  }

  private func serve(
    reader: AsyncStream<Data>,
    write: @escaping @Sendable (Data) async throws -> Void,
    close: @escaping @Sendable () -> Void,
    deviceID: UUID
  ) {
    let connectionID = UUID()
    // A streaming response never reads again, so a phone that vanished is
    // only noticed when a write fails; cancelling the serve task then ends
    // the stream instead of producing into a dead connection.
    let serveTaskBox = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    let connection = SocketConnection(
      id: connectionID,
      router: router,
      reader: reader,
      write: { data in
        do {
          try await write(data)
        } catch {
          close()
          serveTaskBox.withLock { $0 }?.cancel()
        }
      },
      close: close,
      context: { [weak devices] in
        devices?.permission(for: deviceID).map { .remote(deviceID: deviceID, permission: $0) }
      }
    )
    let task = Task.detached { [weak self] in
      await connection.serve()
      await self?.connectionEnded(connectionID)
    }
    serveTaskBox.withLock { $0 = task }
    connections[connectionID] = LiveConnection(deviceID: deviceID, task: task, close: close)
    connectedDeviceIDs.insert(deviceID)
    logger.info("device \(deviceID.uuidString, privacy: .public) connected")
  }

  private func connectionEnded(_ connectionID: UUID) {
    guard let ended = connections.removeValue(forKey: connectionID) else { return }
    // A channel of a multiplexed session outlives its serve task unless it
    // is closed here; for a transport this is a no-op by now.
    ended.close()
    refreshConnectedDevices()
    logger.info("device \(ended.deviceID.uuidString, privacy: .public) disconnected")
  }

  /// Runs before the store reconciles the listener, so a connected
  /// device's grace is in place when its key goes away.
  private func deviceRevoked(_ deviceID: UUID) {
    if connectedDeviceIDs.contains(deviceID) {
      revokedGraceTask?.cancel()
      revokedGraceTask = Task { [weak self, revokedGracePeriod] in
        try? await Task.sleep(for: revokedGracePeriod)
        guard !Task.isCancelled, let self else { return }
        self.revokedGraceTask = nil
        self.reconcileListener()
      }
    }
    dropConnections(of: deviceID)
  }

  private func dropConnections(of deviceID: UUID) {
    for (id, live) in connections where live.deviceID == deviceID {
      closeConnection(id)
    }
    for (id, live) in muxSessions where live.deviceID == deviceID {
      closeMuxSession(id)
    }
  }

  /// Cancels the serve task, which ends any event stream with its final
  /// frame and closes the transport; the delayed close is the backstop
  /// for a connection stuck in a write.
  private func closeConnection(_ connectionID: UUID) {
    guard let live = connections.removeValue(forKey: connectionID) else { return }
    live.task.cancel()
    let close = live.close
    Task.detached {
      try? await Task.sleep(for: .seconds(1))
      close()
    }
    refreshConnectedDevices()
  }

  private func refreshConnectedDevices() {
    connectedDeviceIDs = Set(connections.values.map(\.deviceID)).union(muxSessions.values.map(\.deviceID))
  }

  /// Arms one timer for the earliest pending pairing's deadline. Runs on
  /// every reconcile, so pairings loaded at launch and codes issued while
  /// another is still pending each expire on time, not when the newest
  /// code does.
  private func scheduleExpiry() {
    expiryTask?.cancel()
    expiryTask = nil
    guard let deadline = devices.nextPendingExpiry() else { return }
    let delay = max(deadline.timeIntervalSince(devices.currentDate()), 0)
    expiryTask = Task { [weak self] in
      // The slack keeps a wake-up a hair early from re-arming a zero delay.
      try? await Task.sleep(for: .seconds(delay) + .milliseconds(500))
      guard !Task.isCancelled, let self else { return }
      self.devices.pruneExpiredPending()
      self.scheduleExpiry()
    }
  }
}
