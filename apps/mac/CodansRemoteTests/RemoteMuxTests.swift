import Foundation
import Testing

@testable import CodansRemote

/// A client and a server `RemoteMuxSession` joined by in-memory pipes.
struct MuxPair: Sendable {
  let client: RemoteMuxSession
  let server: RemoteMuxSession
  private let tasks: [Task<Void, Never>]

  init(maxChannels: Int = RemoteMuxSession.defaultMaxChannels) {
    let (toServer, toServerSink) = AsyncStream<Data>.makeStream()
    let (toClient, toClientSink) = AsyncStream<Data>.makeStream()
    let closeBoth: @Sendable () -> Void = {
      toServerSink.finish()
      toClientSink.finish()
    }
    let client = RemoteMuxSession(
      role: .client, reader: toClient, write: { toServerSink.yield($0) }, close: closeBoth, maxChannels: maxChannels)
    let server = RemoteMuxSession(
      role: .server, reader: toServer, write: { toClientSink.yield($0) }, close: closeBoth, maxChannels: maxChannels)
    self.client = client
    self.server = server
    self.tasks = [Task { await client.run() }, Task { await server.run() }]
  }

  /// Opens a channel and returns both ends of it.
  func channel() async throws -> (client: RemoteMuxChannel, server: RemoteMuxChannel) {
    let opened = try await client.openChannel()
    var iterator = server.incoming.makeAsyncIterator()
    let accepted = try #require(await iterator.next())
    return (opened, accepted)
  }

  /// Reads until `count` bytes arrived or the stream ended. A stream may be
  /// read again afterwards: what it buffered stays with the stream.
  static func read(_ count: Int, from stream: AsyncStream<Data>) async -> Data {
    var data = Data()
    for await chunk in stream {
      data.append(chunk)
      if data.count >= count { break }
    }
    return data
  }
}

struct RemoteMuxTests {
  private static func decodeOne(_ bytes: Data) throws -> RemoteMux.Frame? {
    var buffer = bytes
    return try RemoteMux.decode(from: &buffer)
  }

  @Test
  func framesRoundTripAndWaitForMoreBytes() throws {
    let frame = RemoteMux.Frame(type: .data, channel: 0x0102_0304, payload: Data("hello".utf8))
    let close = RemoteMux.Frame(type: .close, channel: 7)
    var buffer = RemoteMux.encode(frame) + RemoteMux.encode(close)
    #expect(try Self.decodeOne(Data(buffer.prefix(11))) == nil)
    let first = try RemoteMux.decode(from: &buffer)
    let second = try RemoteMux.decode(from: &buffer)
    let third = try RemoteMux.decode(from: &buffer)
    #expect(first == frame)
    #expect(second == close)
    #expect(third == nil)
    #expect(buffer.isEmpty)
  }

  @Test
  func malformedFramesAreRejected() {
    #expect(throws: RemoteMux.FrameError.unknownType(9)) {
      try Self.decodeOne(Data([9, 0, 0, 0, 1, 0, 0, 0, 0]))
    }
    #expect(throws: RemoteMux.FrameError.badLength(type: 2, length: 65536)) {
      try Self.decodeOne(Data([2, 0, 0, 0, 1, 0, 1, 0, 0]))
    }
    #expect(throws: RemoteMux.FrameError.badLength(type: 1, length: 1)) {
      try Self.decodeOne(Data([1, 0, 0, 0, 1, 0, 0, 0, 1, 0]))
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func channelsCarryBytesBothWaysWithoutMixing() async throws {
    let pair = MuxPair()
    let first = try await pair.channel()
    let second = try await pair.channel()
    try await first.client.write(Data("one".utf8))
    try await second.client.write(Data("two".utf8))
    try await second.server.write(Data("TWO".utf8))
    try await first.server.write(Data("ONE".utf8))

    let firstServer = first.server.makeReader()
    let secondServer = second.server.makeReader()
    let firstClient = first.client.makeReader()
    let secondClient = second.client.makeReader()
    #expect(await MuxPair.read(3, from: firstServer) == Data("one".utf8))
    #expect(await MuxPair.read(3, from: secondServer) == Data("two".utf8))
    #expect(await MuxPair.read(3, from: firstClient) == Data("ONE".utf8))
    #expect(await MuxPair.read(3, from: secondClient) == Data("TWO".utf8))
    await pair.client.close()
  }

  /// A write larger than one frame arrives whole and in order, and two
  /// writers on one channel never interleave their bytes.
  @Test(.timeLimit(.minutes(1)))
  func largeConcurrentWritesStayWhole() async throws {
    let pair = MuxPair()
    let channel = try await pair.channel()
    let size = RemoteMux.maxPayload * 3 + 17
    let writers = [UInt8(1), UInt8(2)].map { byte in
      Task { try await channel.client.write(Data(repeating: byte, count: size)) }
    }
    let reader = channel.server.makeReader()
    let received = await MuxPair.read(size * 2, from: reader)
    for writer in writers { try await writer.value }
    #expect(received.count == size * 2)
    let firstHalf = received.prefix(size)
    let secondHalf = received.suffix(size)
    #expect(Set(firstHalf).count == 1)
    #expect(Set(secondHalf).count == 1)
    #expect(firstHalf.first != secondHalf.first)
    await pair.client.close()
  }

  /// A sender stops at the window while the consumer does not read, other
  /// channels keep flowing meanwhile, and reading lets the rest through.
  @Test(.timeLimit(.minutes(1)))
  func aStalledChannelDoesNotHoldUpAnother() async throws {
    let pair = MuxPair()
    let busy = try await pair.channel()
    let quiet = try await pair.channel()
    let total = RemoteMux.initialWindow * 2
    let writer = Task { try await busy.server.write(Data(repeating: 7, count: total)) }

    // The busy channel's consumer is not reading: the writer must park at
    // the window instead of buffering everything on the other side.
    try await quiet.server.write(Data("ping".utf8))
    let quietReader = quiet.client.makeReader()
    #expect(await MuxPair.read(4, from: quietReader) == Data("ping".utf8))
    try await Task.sleep(for: .milliseconds(200))
    #expect(!writer.isCancelled)

    let busyReader = busy.client.makeReader()
    let received = await MuxPair.read(total, from: busyReader)
    try await writer.value
    #expect(received.count == total)
    await pair.client.close()
  }

  @Test(.timeLimit(.minutes(1)))
  func closingAChannelEndsThePeersReaderAndWrites() async throws {
    let pair = MuxPair()
    let channel = try await pair.channel()
    try await channel.client.write(Data("bye".utf8))
    channel.client.close()

    let reader = channel.server.makeReader()
    #expect(await MuxPair.read(3, from: reader) == Data("bye".utf8))
    #expect(await MuxPair.read(1, from: reader).isEmpty)
    await #expect(throws: RemoteMuxSession.MuxError.closed) {
      try await channel.server.write(Data("late".utf8))
    }
    #expect(await pair.server.channelCount == 0)
    #expect(await pair.client.channelCount == 0)
    await pair.client.close()
  }

  @Test(.timeLimit(.minutes(1)))
  func aChannelPastTheLimitIsRefused() async throws {
    let pair = MuxPair(maxChannels: 1)
    _ = try await pair.channel()
    await #expect(throws: RemoteMuxSession.MuxError.tooManyChannels) {
      _ = try await pair.client.openChannel()
    }
    await pair.client.close()
  }

  @Test(.timeLimit(.minutes(1)))
  func closingTheSessionEndsEveryChannel() async throws {
    let pair = MuxPair()
    let channel = try await pair.channel()
    let serverReader = channel.server.makeReader()
    let clientReader = channel.client.makeReader()
    await pair.client.close()
    #expect(await MuxPair.read(1, from: clientReader).isEmpty)
    #expect(await MuxPair.read(1, from: serverReader).isEmpty)
    await #expect(throws: RemoteMuxSession.MuxError.closed) {
      try await channel.server.write(Data("x".utf8))
    }
    await #expect(throws: RemoteMuxSession.MuxError.closed) {
      _ = try await pair.client.openChannel()
    }
    #expect(await !pair.server.isOpen)
  }
}
