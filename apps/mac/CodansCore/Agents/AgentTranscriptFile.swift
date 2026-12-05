import Foundation

/// Reads an agent's session record a page at a time: the newest rows
/// first, older ones on request, and whatever was appended since the last
/// read. The record is append-only, one JSON object per line, and can be
/// many megabytes with lines of over 100 kB, so nothing here loads it
/// whole.
///
/// Offsets are byte offsets of line starts. A line still being written
/// (no newline yet) is left for the next read.
public nonisolated enum AgentTranscriptFile {
  public struct Page: Equatable, Sendable {
    public var items: [AgentTranscriptItem]
    /// Where this page starts. 0 when it reaches the top of the record;
    /// otherwise the `before` of the next older page.
    public var startOffset: UInt64
    /// The end of the last complete line read: where `readForward`
    /// continues.
    public var endOffset: UInt64

    public init(items: [AgentTranscriptItem], startOffset: UInt64, endOffset: UInt64) {
      self.items = items
      self.startOffset = startOffset
      self.endOffset = endOffset
    }

    public var hasOlder: Bool { startOffset > 0 }
  }

  public typealias LineDecoder = @Sendable (Data) -> [AgentTranscriptItem]

  /// The first window read from the end, and the most one page reads.
  static let initialWindow: UInt64 = 256 * 1024
  static let maxWindow: UInt64 = 32 * 1024 * 1024

  /// The last lines before `before` (the end of the record when nil) that
  /// hold at least `minItems` items, or everything up to the top when
  /// there are fewer. Nil when the record cannot be read.
  public static func readTail(
    at url: URL, before: UInt64? = nil, minItems: Int, decode: LineDecoder
  ) -> Page? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    let end = min(before ?? size, size)
    guard end > 0 else { return Page(items: [], startOffset: 0, endOffset: 0) }
    var window = initialWindow
    while true {
      let start = end > window ? end - window : 0
      guard (try? handle.seek(toOffset: start)) != nil,
        let data = try? handle.read(upToCount: Int(end - start))
      else { return nil }
      let canGrow = start > 0 && window < maxWindow
      // The window may open in the middle of a line: start after it.
      var firstLine = 0
      if start > 0 {
        guard let newline = data.firstIndex(of: newlineByte) else {
          if canGrow {
            window *= 2
            continue
          }
          return Page(items: [], startOffset: end, endOffset: end)
        }
        firstLine = newline + 1
      }
      guard let lastNewline = data.lastIndex(of: newlineByte), lastNewline + 1 > firstLine else {
        if canGrow {
          window *= 2
          continue
        }
        let offset = start + UInt64(firstLine)
        return Page(items: [], startOffset: offset, endOffset: offset)
      }
      let lines = decodeLines(data, from: firstLine, to: lastNewline + 1, decode: decode)
      let total = lines.reduce(0) { $0 + $1.items.count }
      if total < minItems, canGrow {
        window *= 2
        continue
      }
      // Keep the newest lines that reach `minItems`.
      var kept = 0
      var first = lines.count
      while first > 0, kept < minItems {
        first -= 1
        kept += lines[first].items.count
      }
      let startOffset = first < lines.count ? start + UInt64(lines[first].offset) : start + UInt64(firstLine)
      return Page(
        items: lines[first...].flatMap { $0.items },
        startOffset: startOffset,
        endOffset: start + UInt64(lastNewline + 1))
    }
  }

  /// The complete lines from `offset` to the end. Nil when the record
  /// cannot be read or is shorter than `offset` (it was replaced): the
  /// caller starts over from `readTail`.
  public static func readForward(at url: URL, from offset: UInt64, decode: LineDecoder) -> Page? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd(), size >= offset else { return nil }
    guard size > offset else { return Page(items: [], startOffset: offset, endOffset: offset) }
    guard (try? handle.seek(toOffset: offset)) != nil,
      let data = try? handle.read(upToCount: Int(size - offset))
    else { return nil }
    guard let lastNewline = data.lastIndex(of: newlineByte) else {
      return Page(items: [], startOffset: offset, endOffset: offset)
    }
    let lines = decodeLines(data, from: 0, to: lastNewline + 1, decode: decode)
    return Page(
      items: lines.flatMap { $0.items }, startOffset: offset, endOffset: offset + UInt64(lastNewline + 1))
  }

  private static let newlineByte = UInt8(ascii: "\n")

  /// The lines of `data[from..<to]`, each with its offset in `data`.
  /// `to` is just past a newline.
  private static func decodeLines(
    _ data: Data, from: Int, to: Int, decode: LineDecoder
  ) -> [(offset: Int, items: [AgentTranscriptItem])] {
    var lines: [(offset: Int, items: [AgentTranscriptItem])] = []
    var lineStart = from
    while lineStart < to {
      let lineEnd = data[lineStart..<to].firstIndex(of: newlineByte) ?? to
      if lineEnd > lineStart {
        lines.append((lineStart, decode(data.subdata(in: lineStart..<lineEnd))))
      }
      lineStart = lineEnd + 1
    }
    return lines
  }
}
