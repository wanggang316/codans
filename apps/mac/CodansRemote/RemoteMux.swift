import CodansIPC
import Foundation
import Network

/// Channels inside one authenticated gateway connection (design doc D73).
///
/// A phone used to open one TLS-PSK connection per logical connection:
/// control, events, and one per live terminal stream. Through the relay each
/// of those is a WebSocket of its own, a notice to the Mac and a handshake.
/// With the mux a session is one connection that carries them all as
/// channels. Each channel is an ordinary byte stream, so both ends keep the
/// code they had: the Mac serves a channel with its own `SocketConnection`
/// (one connection's frames are still served serially, D10) and the phone
/// runs a `RemoteRPCClient` on it.
///
/// Wire format, after the handshake: `type(1) channel(4, BE) length(4, BE)
/// payload`. The client opens channels; either side closes one. Every
/// channel has a receive window: a sender may have at most `initialWindow`
/// bytes outstanding that the receiving consumer has not taken, so a busy
/// terminal stream cannot fill the connection's buffers ahead of a control
/// call's answer, which is what separate connections gave for free (D33).
public enum RemoteMux {
  /// The version a client offers in its peer proof and a server names in
  /// its accept frame and in `HelloResponse.remoteMux`.
  public static let version = HelloResponse.supportedRemoteMux
  /// Largest payload of one frame. Small, so channels take turns.
  public static let maxPayload = 16 * 1024
  /// Bytes a sender may have outstanding on one channel.
  public static let initialWindow = 256 * 1024
  /// A receiver returns credit once its consumer has taken this much.
  static let windowUpdateThreshold = 64 * 1024
  static let headerLength = 9

  public enum FrameType: UInt8, Sendable {
    /// Client to server: a new channel. No payload.
    case open = 1
    case data = 2
    /// Either side: no more data on this channel. No payload.
    case close = 3
    /// Receiver to sender: 4 bytes (big-endian) of new credit.
    case window = 4
  }

  public struct Frame: Equatable, Sendable {
    public let type: FrameType
    public let channel: UInt32
    public let payload: Data

    public init(type: FrameType, channel: UInt32, payload: Data = Data()) {
      self.type = type
      self.channel = channel
      self.payload = payload
    }
  }

  public enum FrameError: Error, Equatable, Sendable {
    case unknownType(UInt8)
    case badLength(type: UInt8, length: Int)
  }

  /// The frame a server sends, length-prefixed like the peer proof, right
  /// after a proof that offered the mux. Everything after it is mux frames.
  public struct Accept: Codable, Equatable, Sendable {
    public let mux: Int

    public init(mux: Int = RemoteMux.version) {
      self.mux = mux
    }
  }

  public static func encode(_ frame: Frame) -> Data {
    var data = Data(capacity: headerLength + frame.payload.count)
    data.append(frame.type.rawValue)
    appendBigEndian(frame.channel, to: &data)
    appendBigEndian(UInt32(frame.payload.count), to: &data)
    data.append(frame.payload)
    return data
  }

  /// Removes one complete frame from the front of `buffer`. Returns nil
  /// when more bytes are needed.
  public static func decode(from buffer: inout Data) throws -> Frame? {
    guard buffer.count >= headerLength else { return nil }
    let base = buffer.startIndex
    let rawType = buffer[base]
    guard let type = FrameType(rawValue: rawType) else { throw FrameError.unknownType(rawType) }
    let channel = bigEndian(buffer, at: base + 1)
    let length = Int(bigEndian(buffer, at: base + 5))
    let isValidLength: Bool
    switch type {
    case .open, .close: isValidLength = length == 0
    case .window: isValidLength = length == 4
    case .data: isValidLength = length > 0 && length <= maxPayload
    }
    guard isValidLength else { throw FrameError.badLength(type: rawType, length: length) }
    guard buffer.count >= headerLength + length else { return nil }
    let payloadStart = base + headerLength
    let payload = Data(buffer[payloadStart..<(payloadStart + length)])
    buffer = Data(buffer[(payloadStart + length)...])
    return Frame(type: type, channel: channel, payload: payload)
  }

  static func windowPayload(_ credit: Int) -> Data {
    var data = Data(capacity: 4)
    appendBigEndian(UInt32(credit), to: &data)
    return data
  }

  static func credit(fromWindowPayload payload: Data) -> Int {
    Int(bigEndian(payload, at: payload.startIndex))
  }

  private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
    data.append(UInt8(truncatingIfNeeded: value >> 24))
    data.append(UInt8(truncatingIfNeeded: value >> 16))
    data.append(UInt8(truncatingIfNeeded: value >> 8))
    data.append(UInt8(truncatingIfNeeded: value))
  }

  private static func bigEndian(_ data: Data, at index: Data.Index) -> UInt32 {
    (UInt32(data[index]) << 24) | (UInt32(data[index + 1]) << 16) | (UInt32(data[index + 2]) << 8)
      | UInt32(data[index + 3])
  }
}

/// One channel of a `RemoteMuxSession`: the same three pieces an
/// `NWFrameTransport` hands the IPC layer.
public struct RemoteMuxChannel: Sendable {
  public let id: UInt32
  private let session: RemoteMuxSession

  init(id: UInt32, session: RemoteMuxSession) {
    self.id = id
    self.session = session
  }

  /// Inbound bytes until either side closes the channel or the session
  /// ends. Call once. Ending iteration early closes the channel.
  public func makeReader() -> AsyncStream<Data> {
    let session = self.session
    let id = self.id
    return AsyncStream(
      unfolding: { await session.next(on: id) },
      onCancel: { Task { await session.closeChannel(id) } }
    )
  }

  /// Sends bytes, waiting for the peer's window when it is full. One call's
  /// bytes are never interleaved with another call's on this channel.
  public func write(_ data: Data) async throws {
    try await session.send(data, on: id)
  }

  public func close() {
    let session = self.session
    let id = self.id
    Task { await session.closeChannel(id) }
  }
}

/// Both ends of the mux over one byte stream. `run()` reads until the
/// stream ends; `close()` or a failed write ends every channel.
public actor RemoteMuxSession {
  public enum Role: Sendable {
    case client
    case server
  }

  public enum MuxError: Error, Equatable, Sendable {
    /// The channel or the session is closed.
    case closed
    case tooManyChannels
  }

  /// Channels a session may hold at once: control, events, the four
  /// terminal streams a caller may have (D33), and two to spare.
  public static let defaultMaxChannels = 8

  private struct ChannelState {
    var inbound: [Data] = []
    var inboundBytes = 0
    var pull: CheckedContinuation<Data?, Never>?
    var consumedSinceGrant = 0
    var sendCredit = RemoteMux.initialWindow
    var creditWaiters: [CheckedContinuation<Void, Never>] = []
    var isWriting = false
    var writeWaiters: [CheckedContinuation<Void, Never>] = []
    /// The peer sent `close`, or the session ended: nothing more arrives
    /// and nothing more may be sent.
    var peerClosed = false
  }

  private let role: Role
  private let writeTransport: @Sendable (Data) async throws -> Void
  private let closeTransport: @Sendable () -> Void
  private let maxChannels: Int
  private var pendingReader: AsyncStream<Data>?
  private var channels: [UInt32: ChannelState] = [:]
  private var nextChannelID: UInt32 = 1
  private var isClosed = false
  private let incomingContinuation: AsyncStream<RemoteMuxChannel>.Continuation

  /// Channels the client opened; server side only. Ends with the session.
  public nonisolated let incoming: AsyncStream<RemoteMuxChannel>

  public init(
    role: Role,
    reader: AsyncStream<Data>,
    write: @escaping @Sendable (Data) async throws -> Void,
    close: @escaping @Sendable () -> Void,
    maxChannels: Int = RemoteMuxSession.defaultMaxChannels
  ) {
    self.role = role
    self.pendingReader = reader
    self.writeTransport = write
    self.closeTransport = close
    self.maxChannels = maxChannels
    let (stream, continuation) = AsyncStream<RemoteMuxChannel>.makeStream()
    self.incoming = stream
    self.incomingContinuation = continuation
  }

  /// Whether the session can still carry channels.
  public var isOpen: Bool { !isClosed }

  /// How many channels are open; for tests and limits.
  public var channelCount: Int { channels.count }

  /// Reads the byte stream until it ends or the peer breaks the protocol,
  /// then ends every channel. Call once.
  public func run() async {
    guard let reader = pendingReader else { return }
    pendingReader = nil
    var buffer = Data()
    read: for await chunk in reader {
      buffer.append(chunk)
      do {
        while let frame = try RemoteMux.decode(from: &buffer) {
          guard await handle(frame) else { break read }
        }
      } catch {
        break
      }
      if isClosed { break }
    }
    shutdown()
  }

  /// Opens a channel; client side only.
  public func openChannel() async throws -> RemoteMuxChannel {
    guard !isClosed, role == .client else { throw MuxError.closed }
    guard channels.count < maxChannels else { throw MuxError.tooManyChannels }
    let id = nextChannelID
    nextChannelID &+= 1
    channels[id] = ChannelState()
    do {
      try await sendFrame(RemoteMux.Frame(type: .open, channel: id))
    } catch {
      channels[id] = nil
      throw error
    }
    return RemoteMuxChannel(id: id, session: self)
  }

  /// Ends the session and every channel on it.
  public func close() {
    shutdown()
  }

  // MARK: - Channel operations

  func next(on id: UInt32) async -> Data? {
    guard var state = channels[id] else { return nil }
    if !state.inbound.isEmpty {
      let data = state.inbound.removeFirst()
      state.inboundBytes -= data.count
      channels[id] = state
      await consumed(data.count, on: id)
      return data
    }
    if state.peerClosed || isClosed {
      release(id)
      return nil
    }
    // One reader per channel; a second concurrent pull is a caller bug.
    guard state.pull == nil else { return nil }
    return await withCheckedContinuation { continuation in
      channels[id]?.pull = continuation
    }
  }

  func send(_ data: Data, on id: UInt32) async throws {
    guard !data.isEmpty else { return }
    try await lockWrites(on: id)
    defer { unlockWrites(on: id) }
    var offset = data.startIndex
    while offset < data.endIndex {
      try await waitForCredit(on: id)
      guard var state = channels[id], !state.peerClosed else { throw MuxError.closed }
      let count = min(RemoteMux.maxPayload, state.sendCredit, data.endIndex - offset)
      state.sendCredit -= count
      channels[id] = state
      try await sendFrame(
        RemoteMux.Frame(type: .data, channel: id, payload: Data(data[offset..<(offset + count)])))
      offset += count
    }
  }

  func closeChannel(_ id: UInt32) async {
    guard let state = channels[id] else { return }
    release(id)
    if !state.peerClosed, !isClosed {
      try? await sendFrame(RemoteMux.Frame(type: .close, channel: id))
    }
  }

  // MARK: - Internals

  /// Returns false when the peer broke the protocol.
  private func handle(_ frame: RemoteMux.Frame) async -> Bool {
    switch frame.type {
    case .open:
      guard role == .server else { return false }
      guard channels[frame.channel] == nil, channels.count < maxChannels else {
        try? await sendFrame(RemoteMux.Frame(type: .close, channel: frame.channel))
        return true
      }
      channels[frame.channel] = ChannelState()
      incomingContinuation.yield(RemoteMuxChannel(id: frame.channel, session: self))
    case .data:
      // Data for a channel this side already closed is dropped: the peer
      // may have sent it before it saw the close.
      guard var state = channels[frame.channel], !state.peerClosed else { return true }
      guard state.inboundBytes + frame.payload.count <= RemoteMux.initialWindow else { return false }
      if let pull = state.pull {
        state.pull = nil
        channels[frame.channel] = state
        pull.resume(returning: frame.payload)
        await consumed(frame.payload.count, on: frame.channel)
      } else {
        state.inbound.append(frame.payload)
        state.inboundBytes += frame.payload.count
        channels[frame.channel] = state
      }
    case .close:
      guard channels[frame.channel] != nil else { return true }
      endInbound(frame.channel)
    case .window:
      guard var state = channels[frame.channel] else { return true }
      state.sendCredit += RemoteMux.credit(fromWindowPayload: frame.payload)
      guard state.sendCredit <= RemoteMux.initialWindow else { return false }
      let waiters = state.creditWaiters
      state.creditWaiters = []
      channels[frame.channel] = state
      for waiter in waiters { waiter.resume() }
    }
    return true
  }

  /// Returns credit to the sender once the consumer has taken enough.
  private func consumed(_ count: Int, on id: UInt32) async {
    guard var state = channels[id], !state.peerClosed, !isClosed else { return }
    state.consumedSinceGrant += count
    guard state.consumedSinceGrant >= RemoteMux.windowUpdateThreshold else {
      channels[id] = state
      return
    }
    let credit = state.consumedSinceGrant
    state.consumedSinceGrant = 0
    channels[id] = state
    try? await sendFrame(
      RemoteMux.Frame(type: .window, channel: id, payload: RemoteMux.windowPayload(credit)))
  }

  private func waitForCredit(on id: UInt32) async throws {
    while true {
      guard let state = channels[id], !state.peerClosed, !isClosed else { throw MuxError.closed }
      if state.sendCredit > 0 { return }
      await withCheckedContinuation { continuation in
        channels[id]?.creditWaiters.append(continuation)
      }
    }
  }

  private func lockWrites(on id: UInt32) async throws {
    guard let state = channels[id], !state.peerClosed, !isClosed else { throw MuxError.closed }
    if !state.isWriting {
      channels[id]?.isWriting = true
      return
    }
    // The lock is handed over by `unlockWrites`; a channel that went away
    // meanwhile wakes the waiter to find that out.
    await withCheckedContinuation { continuation in
      channels[id]?.writeWaiters.append(continuation)
    }
    guard let now = channels[id], !now.peerClosed, !isClosed else { throw MuxError.closed }
  }

  private func unlockWrites(on id: UInt32) {
    guard var state = channels[id] else { return }
    if state.writeWaiters.isEmpty {
      state.isWriting = false
      channels[id] = state
    } else {
      let next = state.writeWaiters.removeFirst()
      channels[id] = state
      next.resume()
    }
  }

  /// The peer will send nothing more on `id`: the reader ends once it has
  /// taken what is buffered, and writers fail.
  private func endInbound(_ id: UInt32) {
    guard var state = channels[id] else { return }
    state.peerClosed = true
    let pull = state.pull
    state.pull = nil
    let creditWaiters = state.creditWaiters
    state.creditWaiters = []
    let writeWaiters = state.writeWaiters
    state.writeWaiters = []
    channels[id] = state
    if let pull {
      // A waiting reader means the buffer is empty.
      channels[id] = nil
      pull.resume(returning: nil)
    }
    for waiter in creditWaiters { waiter.resume() }
    for waiter in writeWaiters { waiter.resume() }
  }

  /// Forgets `id` and wakes everything waiting on it.
  private func release(_ id: UInt32) {
    guard let state = channels.removeValue(forKey: id) else { return }
    state.pull?.resume(returning: nil)
    for waiter in state.creditWaiters { waiter.resume() }
    for waiter in state.writeWaiters { waiter.resume() }
  }

  private func sendFrame(_ frame: RemoteMux.Frame) async throws {
    guard !isClosed else { throw MuxError.closed }
    do {
      try await writeTransport(RemoteMux.encode(frame))
    } catch {
      shutdown()
      throw MuxError.closed
    }
  }

  private func shutdown() {
    guard !isClosed else { return }
    isClosed = true
    for id in Array(channels.keys) { endInbound(id) }
    incomingContinuation.finish()
    closeTransport()
  }
}

/// The phone's end of a multiplexed gateway connection: one TLS-PSK
/// session on which every `RemoteRPCClient` of a session is a channel.
public final class RemoteMuxConnection: Sendable {
  private let session: RemoteMuxSession
  private let runTask: Task<Void, Never>

  init(session: RemoteMuxSession) {
    self.session = session
    self.runTask = Task { await session.run() }
  }

  /// Connects to a gateway that advertised the mux
  /// (`HelloResponse.remoteMux`), authenticates and waits for its accept.
  public static func connect(
    to endpoint: NWEndpoint,
    credential: RemoteTLS.PSKCredential,
    timeout: Duration = RemoteHandshake.defaultTimeout
  ) async throws -> RemoteMuxConnection {
    let transport = try await RemoteHandshake.connect(
      to: endpoint, credential: credential, timeout: timeout, offeringMux: true)
    return RemoteMuxConnection(
      session: RemoteMuxSession(
        role: .client,
        reader: transport.makeReader(),
        write: { try await transport.write($0) },
        close: { transport.close() }
      ))
  }

  /// Opens a channel and performs `system.hello` on it.
  public func openClient(
    hello request: HelloRequest,
    timeout: Duration = RemoteHandshake.defaultTimeout
  ) async throws -> RemoteRPCClient {
    let channel = try await session.openChannel()
    let client = RemoteRPCClient(
      reader: channel.makeReader(),
      write: { try await channel.write($0) },
      close: { channel.close() }
    )
    do {
      _ = try await client.hello(request, timeout: timeout)
    } catch {
      await client.close()
      throw error
    }
    return client
  }

  public var isOpen: Bool {
    get async { await session.isOpen }
  }

  public func close() async {
    await session.close()
    runTask.cancel()
  }
}
