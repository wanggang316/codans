import Testing

@testable import CodansMobile

/// The numbered choices read off an agent's screen while it waits.
struct AgentPromptOptionsTests {
  private typealias Option = AgentPromptOptions.Option

  @Test
  func aQuestionWithDescriptionsGivesItsOptionsInOrder() {
    let screen = [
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
    ]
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
}
