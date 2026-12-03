import CodansIPC
import ComposableArchitecture
import Foundation
import Testing

@testable import CodansMobile

/// Skill completion in the New Agent prompt: which call is being typed,
/// what it lists, and what a pick writes.
@MainActor
struct ComposerSkillsTests {
  private nonisolated static let review = IPC.AgentSkillSummary(
    name: "code-review", summary: "Review a change", call: "/code-review")
  private nonisolated static let release = IPC.AgentSkillSummary(
    name: "release", summary: "Cut a stable build", call: "/release")
  private nonisolated static let tdd = IPC.AgentSkillSummary(name: "tdd", summary: nil, call: "/tdd")
  private nonisolated static let response = IPC.AgentSkillsResponse(
    skills: [review, release, tdd], callPrefix: "/", leadingOnly: false)

  @Test
  func theTypedCallIsTheTokenThePromptEndsWith() {
    #expect(ComposerSkills.typed(in: "fix it /rev", prefix: "/", leadingOnly: false)?.needle == "rev")
    #expect(ComposerSkills.typed(in: "/", prefix: "/", leadingOnly: false)?.needle == "")
    // A slash inside a word is a path, not a call.
    #expect(ComposerSkills.typed(in: "see docs/rev", prefix: "/", leadingOnly: false) == nil)
    #expect(ComposerSkills.typed(in: "/rev done", prefix: "/", leadingOnly: false) == nil)
    #expect(ComposerSkills.typed(in: "fix it", prefix: "/", leadingOnly: false) == nil)
  }

  @Test
  func aLeadingCallIsOnlyTheFirstToken() {
    #expect(ComposerSkills.typed(in: " $rev", prefix: "$", leadingOnly: true)?.needle == "rev")
    #expect(ComposerSkills.typed(in: "fix $rev", prefix: "$", leadingOnly: true) == nil)
    #expect(ComposerSkills.typed(in: "$rev fix", prefix: "$", leadingOnly: true) == nil)
    // The Skills button put the prefix before a prompt already typed.
    #expect(ComposerSkills.typed(in: "$ fix", prefix: "$", leadingOnly: true)?.needle == "")
  }

  @Test
  func matchesRankNamePrefixThenNameThenSummary() {
    let skills = [Self.review, Self.release, Self.tdd]
    #expect(ComposerSkills.matches(skills, needle: "", prefix: "/") == skills)
    #expect(ComposerSkills.matches(skills, needle: "RE", prefix: "/") == [Self.release, Self.review])
    #expect(ComposerSkills.matches(skills, needle: "stable", prefix: "/") == [Self.release])
    #expect(ComposerSkills.matches(skills, needle: "zzz", prefix: "/").isEmpty)
    // The Pi spelling matches with or without its marker.
    let pi = IPC.AgentSkillSummary(name: "tdd", summary: nil, call: "/skill:tdd")
    #expect(ComposerSkills.matches([pi], needle: "skill:t", prefix: "/") == [pi])
    #expect(ComposerSkills.matches([pi], needle: "td", prefix: "/") == [pi])
  }

  @Test
  func aPickReplacesTheTypedCall() throws {
    let text = "fix it /rev"
    let typed = try #require(ComposerSkills.typed(in: text, prefix: "/", leadingOnly: false))
    #expect(ComposerSkills.completing(text, typed: typed, with: Self.review) == "fix it /code-review ")
    let leading = "$ fix"
    let first = try #require(ComposerSkills.typed(in: leading, prefix: "$", leadingOnly: true))
    let codex = IPC.AgentSkillSummary(name: "tdd", summary: nil, call: "$tdd")
    #expect(ComposerSkills.completing(leading, typed: first, with: codex) == "$tdd fix")
  }

  @Test
  func theSkillsButtonStartsACallWhereOneCanRun() {
    #expect(ComposerSkills.insertingPrefix("/", into: "", leadingOnly: false) == "/")
    #expect(ComposerSkills.insertingPrefix("/", into: "fix it", leadingOnly: false) == "fix it /")
    #expect(ComposerSkills.insertingPrefix("/", into: "fix it ", leadingOnly: false) == "fix it /")
    #expect(ComposerSkills.insertingPrefix("$", into: "fix it", leadingOnly: true) == "$ fix it")
    #expect(ComposerSkills.insertingPrefix("$", into: "", leadingOnly: true) == "$")
  }

  // MARK: - Reducer

  private func state(target: ComposerFeature.Target) -> ComposerFeature.State {
    var state = ComposerFeature.State()
    state.isConnectionLive = true
    state.profiles = [Fixtures.profile("Claude")]
    state.target = target
    return state
  }

  @Test
  func skillsLoadForTheAgentAndTargetAndAgainWhenEitherChanges() async throws {
    let asked = LockIsolated<[SkillQuery]>([])
    let initial = state(target: .worktree(projectID: "P", worktreeID: "W"))
    let profileID = try #require(initial.profile?.id)
    let store = TestStore(initialState: initial) {
      ComposerFeature()
    } withDependencies: {
      $0.remoteClient.listSkills = { query in
        asked.withValue { $0.append(query) }
        return Self.response
      }
    }
    let inWorktree = SkillQuery(profileID: profileID, projectID: "P", worktreeID: "W")

    await store.send(.loadSkills) { $0.skillsQuery = inWorktree }
    await store.receive(\.skillsLoaded) { $0.skills = Self.response }
    // Already here: nothing is read again.
    await store.send(.loadSkills)

    await store.send(.targetSelected(.branch(projectID: "P", ref: "origin/feature"))) {
      $0.target = .branch(projectID: "P", ref: "origin/feature")
    }
    let onBranch = SkillQuery(profileID: profileID, projectID: "P", sourceRef: "origin/feature")
    await store.send(.loadSkills) {
      $0.skills = nil
      $0.skillsQuery = onBranch
    }
    await store.receive(\.skillsLoaded) { $0.skills = Self.response }
    #expect(asked.value == [inWorktree, onBranch])
  }

  @Test
  func aMacWithoutTheMethodLeavesThePromptPlain() async {
    let store = TestStore(initialState: state(target: .worktree(projectID: "P", worktreeID: "W"))) {
      ComposerFeature()
    } withDependencies: {
      $0.remoteClient.listSkills = { _ in throw RemoteFailure(.other, "method not found") }
    }
    store.exhaustivity = .off

    await store.send(.loadSkills)
    await store.receive(\.skillsLoaded)
    #expect(store.state.skills == nil)
    #expect(store.state.skillsQuery == nil)
    #expect(!store.state.offersSkills)
  }

  @Test
  func theListFollowsWhatIsTyped() {
    var typing = state(target: .worktree(projectID: "P", worktreeID: "W"))
    typing.skills = Self.response
    typing.prompt = "fix it /td"
    #expect(typing.skillMatches == [Self.tdd])
    typing.prompt = "fix it /td now"
    #expect(typing.skillMatches.isEmpty)
  }

  @Test
  func theButtonOpensTheListAndAPickWritesTheCall() async {
    var initial = state(target: .worktree(projectID: "P", worktreeID: "W"))
    initial.skills = Self.response
    initial.prompt = "fix it"
    let store = TestStore(initialState: initial) { ComposerFeature() }

    #expect(store.state.skillMatches.isEmpty)
    await store.send(.skillsTapped) { $0.prompt = "fix it /" }
    #expect(store.state.skillMatches == [Self.review, Self.release, Self.tdd])
    await store.send(.skillPicked(Self.tdd)) { $0.prompt = "fix it /tdd " }
    #expect(store.state.skillMatches.isEmpty)
  }
}

/// Attaching a file of the Mac's project to the prompt by its path.
@MainActor
struct ComposerAttachmentTests {
  @Test
  func thePathGoesAtTheEndAsOneWord() {
    #expect(ComposerAttachment.inserting("docs/a.md", into: "") == "docs/a.md ")
    #expect(ComposerAttachment.inserting("docs/a.md", into: "read") == "read docs/a.md ")
    #expect(ComposerAttachment.inserting("docs/a.md", into: "read ") == "read docs/a.md ")
    #expect(ComposerAttachment.inserting("my notes/it's.md", into: "") == "'my notes/it'\\''s.md' ")
    #expect(ComposerAttachment.quoted("设计/a.md") == "设计/a.md")
    #expect(ComposerAttachment.quoted("a$b") == "'a$b'")
  }

  @Test
  func pathsStepDownAndUp() {
    #expect(ComposerAttachment.child("docs", of: "") == "docs")
    #expect(ComposerAttachment.child("a.md", of: "docs/design") == "docs/design/a.md")
    #expect(ComposerAttachment.parent(of: "docs/design") == "docs")
    #expect(ComposerAttachment.parent(of: "docs").isEmpty)
    #expect(ComposerAttachment.parent(of: "").isEmpty)
  }

  @Test
  func theBrowserListsADirectoryAndAPickClosesIt() async {
    let asked = LockIsolated<[[String?]]>([])
    let docs = IPC.FileListResponse(
      path: "docs", entries: [IPC.FileEntry(name: "architecture.md", isDirectory: false)], isTruncated: false)
    var initial = ComposerFeature.State()
    initial.target = .worktree(projectID: "P", worktreeID: "W")
    initial.prompt = "review"
    let store = TestStore(initialState: initial) {
      ComposerFeature()
    } withDependencies: {
      $0.remoteClient.listFiles = { projectID, worktreeID, path in
        asked.withValue { $0.append([projectID, worktreeID, path]) }
        return docs
      }
    }

    await store.send(.filesOpened(path: "docs")) { $0.files = ComposerFeature.FileBrowser(path: "docs") }
    await store.receive(\.filesLoaded) { $0.files?.listing = docs }
    #expect(asked.value == [["P", "W", "docs"]])
    await store.send(.fileAttached("docs/architecture.md")) {
      $0.files = nil
      $0.prompt = "review docs/architecture.md "
    }
  }

  @Test
  func aNewWorktreeBrowsesTheMainCheckoutAndAFailureIsShown() async {
    let asked = LockIsolated<[String?]>([])
    var initial = ComposerFeature.State()
    initial.target = .newWorktree(projectID: "P")
    let store = TestStore(initialState: initial) {
      ComposerFeature()
    } withDependencies: {
      $0.remoteClient.listFiles = { _, worktreeID, _ in
        asked.withValue { $0.append(worktreeID) }
        throw RemoteFailure(.other, "method not found")
      }
    }

    await store.send(.filesOpened(path: "")) { $0.files = ComposerFeature.FileBrowser() }
    await store.receive(\.filesLoaded) { $0.files?.failure = "method not found" }
    #expect(asked.value == [nil])
    await store.send(.filesClosed) { $0.files = nil }
  }
}
