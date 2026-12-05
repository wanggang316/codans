import Testing

@testable import CodansMobile

/// The block reader behind an agent's answer in the chat.
struct TranscriptMarkdownTests {
  typealias Block = TranscriptMarkdown.Block

  @Test
  func paragraphsHeadingsAndRules() {
    let blocks = TranscriptMarkdown.blocks("# Title\n\nFirst line\nsecond line\n\n---\n\n### Small")
    #expect(
      blocks == [
        .heading(level: 1, text: "Title"), .paragraph("First line\nsecond line"), .rule,
        .heading(level: 3, text: "Small"),
      ])
  }

  @Test
  func listsKeepTheirMarkersDepthAndContinuationLines() {
    let blocks = TranscriptMarkdown.blocks("- one\n  still one\n  - nested\n2. two\n10) ten")
    #expect(
      blocks == [
        .listItem(marker: "•", depth: 0, text: "one\nstill one"),
        .listItem(marker: "•", depth: 1, text: "nested"),
        .listItem(marker: "2.", depth: 0, text: "two"),
        .listItem(marker: "10.", depth: 0, text: "ten"),
      ])
  }

  @Test
  func fencedCodeKeepsItsLinesAsTheyAre() {
    let blocks = TranscriptMarkdown.blocks("Run:\n```bash\nmake test\n  # not a heading\n```\nDone.")
    #expect(
      blocks == [
        .paragraph("Run:"), .code(language: "bash", text: "make test\n  # not a heading"), .paragraph("Done."),
      ])
  }

  @Test
  func anUnclosedFenceIsStillCode() {
    #expect(TranscriptMarkdown.blocks("```\nhalf") == [.code(language: nil, text: "half")])
  }

  @Test
  func tablesAndQuotes() {
    let blocks = TranscriptMarkdown.blocks("| a | b |\n|---|---|\n| 1 | 2 |\n> note\n> more")
    #expect(blocks == [.table("| a | b |\n|---|---|\n| 1 | 2 |"), .quote("note\nmore")])
  }

  @Test
  func textThatOnlyLooksLikeSyntaxStaysAParagraph() {
    #expect(TranscriptMarkdown.blocks("#hashtag and 3.14 are plain") == [.paragraph("#hashtag and 3.14 are plain")])
    #expect(TranscriptMarkdown.blocks("-flag") == [.paragraph("-flag")])
  }

  @Test
  func inlineSyntaxBecomesAttributes() {
    let text = TranscriptMarkdown.inline("a **bold** `code`")
    #expect(String(text.characters) == "a bold code")
  }
}
