import Foundation
import SwiftUI

/// The block structure of an agent's answer. Agents write CommonMark;
/// this reads the blocks a chat needs (paragraphs, headings, lists,
/// quotes, fenced code, tables as text) and leaves inline syntax to
/// `AttributedString`. Anything it does not know stays readable as a
/// paragraph.
nonisolated enum TranscriptMarkdown {
  nonisolated enum Block: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    /// `marker` is "•" or the item's number ("3.").
    case listItem(marker: String, depth: Int, text: String)
    case quote(String)
    case code(language: String?, text: String)
    /// A table, kept as its source lines and shown in a fixed-width font.
    case table(String)
    case rule
  }

  static func blocks(_ source: String) -> [Block] {
    var blocks: [Block] = []
    var paragraph: [String] = []
    var fence: (marker: String, language: String?, lines: [String])?
    var table: [String] = []

    func flushParagraph() {
      guard !paragraph.isEmpty else { return }
      blocks.append(.paragraph(paragraph.joined(separator: "\n")))
      paragraph = []
    }
    func flushTable() {
      guard !table.isEmpty else { return }
      blocks.append(.table(table.joined(separator: "\n")))
      table = []
    }

    for rawLine in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let line = String(rawLine)
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let open = fence {
        if trimmed.hasPrefix(open.marker), trimmed.allSatisfy({ $0 == open.marker.first }) {
          blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
          fence = nil
        } else {
          fence?.lines.append(line)
        }
        continue
      }
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        flushParagraph()
        flushTable()
        let marker = String(trimmed.prefix(3))
        let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
        fence = (marker, language.isEmpty ? nil : language, [])
        continue
      }
      if trimmed.hasPrefix("|") {
        flushParagraph()
        table.append(trimmed)
        continue
      }
      flushTable()
      if trimmed.isEmpty {
        flushParagraph()
        continue
      }
      if let heading = heading(trimmed) {
        flushParagraph()
        blocks.append(heading)
        continue
      }
      if trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first), trimmed.allSatisfy({ $0 == first }) {
        flushParagraph()
        blocks.append(.rule)
        continue
      }
      if trimmed.hasPrefix(">") {
        flushParagraph()
        let text = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
        if case .quote(let previous)? = blocks.last {
          blocks[blocks.count - 1] = .quote(previous + "\n" + text)
        } else {
          blocks.append(.quote(text))
        }
        continue
      }
      if let item = listItem(line) {
        flushParagraph()
        blocks.append(item)
        continue
      }
      // A line under a list item, indented, continues the item.
      if paragraph.isEmpty, line.hasPrefix("  "), case .listItem(let marker, let depth, let text)? = blocks.last {
        blocks[blocks.count - 1] = .listItem(marker: marker, depth: depth, text: text + "\n" + trimmed)
        continue
      }
      paragraph.append(trimmed)
    }
    // An unclosed fence: the answer was cut, or is still being written.
    if let open = fence {
      blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
    }
    flushParagraph()
    flushTable()
    return blocks
  }

  private static func heading(_ trimmed: String) -> Block? {
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.first == " " else { return nil }
    return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
  }

  private static func listItem(_ line: String) -> Block? {
    let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    let body = line.drop { $0 == " " || $0 == "\t" }
    let depth = min(indent / 2, 4)
    if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
      return .listItem(marker: "•", depth: depth, text: body.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }
    let digits = body.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 4 else { return nil }
    let rest = body.dropFirst(digits.count)
    guard let delimiter = rest.first, delimiter == "." || delimiter == ")", rest.dropFirst().first == " " else {
      return nil
    }
    return .listItem(
      marker: "\(digits).", depth: depth, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
  }

  /// Inline Markdown (emphasis, code, links) as attributed text; the
  /// source as it is when it does not parse.
  static func inline(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }
}

/// An agent's answer, drawn block by block.
struct TranscriptMarkdownView: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(TranscriptMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
        view(for: block)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func view(for block: TranscriptMarkdown.Block) -> some View {
    switch block {
    case .paragraph(let text):
      Text(TranscriptMarkdown.inline(text))
        .font(.body)
        .foregroundStyle(Color.ink)
        .fixedSize(horizontal: false, vertical: true)
    case .heading(let level, let text):
      Text(TranscriptMarkdown.inline(text))
        .font(level <= 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
        .foregroundStyle(Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 2)
        .accessibilityAddTraits(.isHeader)
    case .listItem(let marker, let depth, let text):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(marker)
          .font(.body.monospacedDigit())
          .foregroundStyle(Color.inkSecondary)
        Text(TranscriptMarkdown.inline(text))
          .font(.body)
          .foregroundStyle(Color.ink)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.leading, CGFloat(depth) * 16)
    case .quote(let text):
      Text(TranscriptMarkdown.inline(text))
        .font(.body)
        .foregroundStyle(Color.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          RoundedRectangle(cornerRadius: 1.5).fill(Color.hairline).frame(width: 3)
        }
    case .code(_, let text), .table(let text):
      TranscriptCodeBlock(text: text)
    case .rule:
      Rectangle().fill(Color.hairline).frame(height: 1)
    }
  }
}

/// Fixed-width text that scrolls sideways instead of wrapping: code, a
/// table, a tool's output.
struct TranscriptCodeBlock: View {
  let text: String
  var ink: Color = .ink

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      Text(text)
        .font(.system(size: 13, design: .monospaced))
        .foregroundStyle(ink)
        .textSelection(.enabled)
        .padding(10)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.surfaceElevated, in: .rect(cornerRadius: 10))
  }
}
