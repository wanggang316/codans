import Testing

@testable import CodansMobile

/// The numbered choices read off an agent's screen while it waits.
struct AgentPromptOptionsTests {
  private typealias Option = AgentPromptOptions.Option

  @Test
  func aQuestionWithDescriptionsGivesItsOptionsInOrder() {
    let screen = rows(columns: 64, [
      "❯ Use the question tool to ask me which retry strategy I prefer.",
      "────────────────────────────────",
      " ☐ Retry",
      "",
      "Which retry strategy do you prefer for checkout requests?",
      "",
      "❯ 1. Exp backoff + jitter (Recommended)",
      "     Delay doubles each attempt with random jitter, capped at",
      "     a few retries.",
      "  2. Fixed interval",
      "     Retry at a constant delay (e.g. every 1s) up to N times.",
      "  3. No auto retry",
      "  4. Type something.",
      "────────────────────────────────",
      "  5. Chat about this",
      "",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])
    #expect(
      AgentPromptOptions.options(in: screen) == [
        Option(number: 1, title: "Exp backoff + jitter (Recommended)"),
        Option(number: 2, title: "Fixed interval"),
        Option(number: 3, title: "No auto retry"),
        Option(number: 4, title: "Type something."),
        Option(number: 5, title: "Chat about this"),
      ])
  }

  @Test
  func aPermissionPromptInsideABoxIsRead() {
    let screen = [
      "╭──────────────────────────────────────╮",
      "│ Bash command                         │",
      "│   rm NOTES.md                        │",
      "│ Do you want to proceed?              │",
      "│ ❯ 1. Yes                             │",
      "│   2. Yes, and don't ask again        │",
      "│   3. No, and tell Claude what to do  │",
      "╰──────────────────────────────────────╯",
    ]
    #expect(
      AgentPromptOptions.options(in: screen) == [
        Option(number: 1, title: "Yes"),
        Option(number: 2, title: "Yes, and don't ask again"),
        Option(number: 3, title: "No, and tell Claude what to do"),
      ])
  }

  @Test
  func theCursorMayBeOnAnyOption() {
    let screen = ["  1. Yes", "› 2. No"]
    #expect(AgentPromptOptions.options(in: screen).map(\.number) == [1, 2])
  }

  @Test
  func aNumberedListInTheTranscriptIsNotAPrompt() {
    // No option carries the selection cursor.
    let screen = ["Retry Strategies", "1. Why Retries Exist", "2. Fixed Interval", "3. Backoff"]
    #expect(AgentPromptOptions.options(in: screen).isEmpty)
  }

  @Test
  func anEarlierListDoesNotJoinThePrompt() {
    let screen = [
      "1. First section",
      "2. Second section",
      "Do you want to proceed?",
      "❯ 1. Yes",
      "  2. No",
    ]
    #expect(
      AgentPromptOptions.options(in: screen) == [Option(number: 1, title: "Yes"), Option(number: 2, title: "No")])
  }

  @Test
  func aRunThatDoesNotStartAtOneOrHasOneOptionIsNoPrompt() {
    #expect(AgentPromptOptions.options(in: ["❯ 2. Yes", "  3. No"]).isEmpty)
    #expect(AgentPromptOptions.options(in: ["❯ 1. Yes"]).isEmpty)
    #expect(AgentPromptOptions.options(in: ["❯ 1. Yes", "  3. No"]).isEmpty)
    #expect(AgentPromptOptions.options(in: []).isEmpty)
  }

  @Test
  func onlyOptionsADigitKeyCanPickAreOffered() {
    let screen = (1...11).map { "\($0 == 1 ? "❯" : " ") \($0). Option \($0)" }
    #expect(AgentPromptOptions.options(in: screen).map(\.number) == Array(1...9))
  }

  @Test
  func cellsNeverWrittenReadAsBlank() {
    let screen = ["❯ 1. Yes\0\0\0\0", "  2. No\0\0\0"]
    #expect(AgentPromptOptions.options(in: screen).map(\.title) == ["Yes", "No"])
  }

  /// Rows as the terminal gives them: one character for each cell.
  private func rows(columns: Int, _ lines: [String]) -> [String] {
    lines.map { $0.padding(toLength: columns, withPad: " ", startingAt: 0) }
  }

  @Test
  func aTitleThatWrapsIsReadWhole() {
    let screen = rows(
      columns: 58,
      [
        "Do you want to create TODO.md?",
        "❯ 1. Yes",
        "  2. Yes, and switch to accept edits (auto-approve file",
        "     edits and common file commands) for this session",
        "  3. No, and tell Claude what to do differently (esc)",
      ])
    #expect(
      AgentPromptOptions.options(in: screen).map(\.title) == [
        "Yes",
        "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session",
        "No, and tell Claude what to do differently (esc)",
      ])
  }

  @Test
  func aDescriptionUnderAShortTitleIsNotTheTitle() {
    let screen = rows(
      columns: 58,
      [
        "❯ 1. Biome",
        "     Single Rust binary for lint + format, very fast,",
        "     minimal config.",
        "  2. oxlint",
        "     Rust-based, extremely fast.",
      ])
    #expect(AgentPromptOptions.options(in: screen).map(\.title) == ["Biome", "oxlint"])
  }

  @Test
  func aTitleThatWrapsInsideABoxIsReadWhole() {
    let screen = [
      "│ ❯ 1. Yes                          │",
      "│   2. Yes, and don't ask again for │",
      "│      rm commands in this folder   │",
      "│   3. No                           │",
    ]
    #expect(
      AgentPromptOptions.options(in: screen).map(\.title) == [
        "Yes", "Yes, and don't ask again for rm commands in this folder", "No",
      ])
  }
}
