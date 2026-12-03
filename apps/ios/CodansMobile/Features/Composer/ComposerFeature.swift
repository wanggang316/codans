import CodansIPC
import ComposableArchitecture
import Foundation

/// Starts an agent on the Mac from the phone: pick a worktree (or a new one
/// in a project), pick an agent profile, type the first message, send. The
/// Mac creates the worktree when asked and launches the agent with the
/// message as its prompt, in a background tab so the person at the Mac is
/// not pulled away.
@Reducer
struct ComposerFeature {
  @ObservableState
  struct State: Equatable {
    /// Enabled profiles from `agent.listProfiles`, in the Mac's order.
    var profiles: [IPC.AgentProfileSummary] = []
    var profileID: UUID?
    var target: Target?
    var prompt = ""
    /// Branch for `.newWorktree`; empty means "derive from the prompt".
    var branch = ""
    /// What a new worktree's branch starts from; empty means the Mac's
    /// default (the repository's default remote branch, else `HEAD`).
    var baseRef = ""
    /// Whether the new worktree's options show under the branch name.
    var showsWorktreeOptions = false
    /// The Mac's New Worktree form for `optionsProjectID`: branches and the
    /// project's defaults. Nil until loaded, and for a Mac from before
    /// `hierarchy.worktreeOptions`; the page then takes a typed base ref and
    /// the Mac's own fetch and copy settings apply.
    var options: IPC.WorktreeOptions?
    var optionsProjectID: String?
    var isLoadingOptions = false
    /// The form's switches, seeded from `options`. Sent only with options.
    var fetchOrigin = true
    var copyIgnored = false
    var copyUntracked = false
    /// The selected agent's skills for `skillsQuery`, from
    /// `agent.listSkills`. Nil until loaded, and for a Mac from before the
    /// method: the prompt then has no completion.
    var skills: IPC.AgentSkillsResponse?
    var skillsQuery: SkillQuery?
    /// The file browser over the Mac's project. Nil while it is closed.
    var files: FileBrowser?
    var isSending = false
    var errorMessage: String?
    /// Where the last launch landed, for the scene that sent it to
    /// navigate to. Cleared when a send starts and once handled, so a
    /// later send that fails never navigates to an earlier result.
    var lastLaunch: Launch?
    /// Mirrors `ConnectionFeature.State.isLive`: a send while the session
    /// is down or still syncing would fail, or act on a stale target.
    var isConnectionLive = false

    var profile: IPC.AgentProfileSummary? {
      profiles.first { $0.id == profileID } ?? profiles.first
    }

    var trimmedPrompt: String {
      prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSend: Bool {
      isConnectionLive && !isSending && target != nil && profile != nil && branchNote == nil
    }

    /// What a new branch starts from: the picked or typed ref, else the
    /// form's default.
    var selectedBaseRef: String? {
      let typed = baseRef.trimmingCharacters(in: .whitespacesAndNewlines)
      return typed.isEmpty ? options?.defaultBaseRef : typed
    }

    /// Local branches no worktree holds: each can be checked out into a new
    /// worktree. A held one is reached through its worktree instead.
    var freeLocalBranches: [String] {
      guard let options else { return [] }
      let held = Set(options.heldBranches.map { $0.lowercased() })
      return options.localBranches.filter { !held.contains($0.lowercased()) }
    }

    /// Remote-tracking refs, in git's order.
    var remoteBranches: [String] {
      guard let options else { return [] }
      let locals = Set(options.localBranches)
      return options.baseRefs.filter { !locals.contains($0) }
    }

    /// Why the typed branch name cannot be a new worktree's, as the Mac's
    /// form says it. Nil without options: the Mac then refuses on send.
    var branchNote: String? {
      guard case .newWorktree = target, let options else { return nil }
      let typed = branch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !typed.isEmpty else { return nil }
      if let held = options.heldBranches.first(where: { $0.lowercased() == typed }) {
        return "“\(held)” is already checked out by a worktree. Choose a different name, or work in that worktree."
      }
      if let local = options.localBranches.first(where: { $0.lowercased() == typed }) {
        return "A branch named “\(local)” already exists. Choose a different name, or pick it under Worktree."
      }
      return nil
    }

    /// The skills to list for the agent and target on the page. Nil when
    /// the agent takes no prompt, so has nowhere to call a skill.
    var wantedSkills: SkillQuery? {
      guard let target, let profile, profile.supportsPrompt else { return nil }
      var query = SkillQuery(profileID: profile.id, projectID: target.projectID)
      switch target {
      case .worktree(_, let worktreeID):
        query.worktreeID = worktreeID
        return query
      case .newWorktree:
        query.sourceRef = selectedBaseRef
      case .branch(_, let ref):
        let checkout = ComposerFeature.checkout(ref, locals: options?.localBranches ?? [])
        query.sourceRef = checkout.baseRef ?? checkout.branch
      }
      if options?.supportsCopy == true {
        query.copyIgnored = copyIgnored
        query.copyUntracked = copyUntracked
      }
      return query
    }

    /// The skill call the prompt ends with, when the agent has skills.
    var typedSkill: ComposerSkills.Typed? {
      guard let skills, let prefix = skills.callPrefix, !skills.skills.isEmpty else { return nil }
      return ComposerSkills.typed(in: prompt, prefix: prefix, leadingOnly: skills.leadingOnly)
    }

    /// The skills the typed call lists. Empty when no call is being typed.
    var skillMatches: [IPC.AgentSkillSummary] {
      guard let skills, let prefix = skills.callPrefix, let typed = typedSkill else { return [] }
      return ComposerSkills.matches(skills.skills, needle: typed.needle, prefix: prefix)
    }

    /// Whether the Skills button has something to open.
    var offersSkills: Bool {
      skills?.callPrefix != nil && skills?.skills.isEmpty == false
    }

    /// The worktree to create, with the form's switches when the Mac sent
    /// its form.
    func spec(branch: String, baseRef: String?) -> NewWorktreeSpec {
      guard let options else { return NewWorktreeSpec(branch: branch, baseRef: baseRef) }
      return NewWorktreeSpec(
        branch: branch, baseRef: baseRef, fetchOrigin: fetchOrigin,
        copyIgnored: options.supportsCopy ? copyIgnored : nil,
        copyUntracked: options.supportsCopy ? copyUntracked : nil)
    }

    /// The branch a new worktree gets: the typed one, else a slug of the
    /// prompt's first words under `agent/`, else (a prompt with no ASCII
    /// words, or none) a timestamp.
    func resolvedBranch(now: Date) -> String {
      let typed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
      if !typed.isEmpty { return typed }
      let slug = ComposerFeature.slug(trimmedPrompt)
      return "agent/" + (slug.isEmpty ? ComposerFeature.stamp(now) : slug)
    }
  }

  /// One directory of the tree the agent starts in, as the browser shows
  /// it.
  struct FileBrowser: Equatable {
    /// Relative to the tree's root; empty is the root.
    var path = ""
    /// Nil while the Mac is asked.
    var listing: IPC.FileListResponse?
    var failure: String?
  }

  enum Target: Equatable, Hashable {
    case worktree(projectID: String, worktreeID: String)
    case newWorktree(projectID: String)
    /// A local branch no worktree holds, or a remote-tracking ref
    /// (`origin/feature`): checked out into a new worktree first.
    case branch(projectID: String, ref: String)

    var projectID: String {
      switch self {
      case .worktree(let projectID, _), .newWorktree(let projectID), .branch(let projectID, _): return projectID
      }
    }

    /// Whether a send creates a worktree first.
    var createsWorktree: Bool {
      if case .worktree = self { return false }
      return true
    }
  }

  /// Where a send lands: an existing worktree, or one to create first.
  private enum Destination: Sendable {
    case existing(worktreeID: String)
    case create(projectID: String, spec: NewWorktreeSpec)
  }

  struct Launch: Equatable {
    let worktreeID: String
    let paneID: String?
  }

  enum Action: BindableAction, Equatable {
    case binding(BindingAction<State>)
    case loadProfiles
    case profilesLoaded([IPC.AgentProfileSummary])
    case profilesFailed(RemoteFailure)
    case profileSelected(UUID)
    case targetSelected(Target)
    /// Reads the New Worktree form of the target's project, unless it is
    /// already here. Sent by the page when it opens and when the project
    /// changes.
    case loadOptions
    case optionsLoaded(projectID: String, IPC.WorktreeOptions?)
    /// Reads the skills for `wantedSkills`, unless they are already here.
    /// Sent by the page when the agent or the target changes.
    case loadSkills
    case skillsLoaded(SkillQuery, IPC.AgentSkillsResponse?)
    /// The Skills button: starts a call, which opens the list.
    case skillsTapped
    case skillPicked(IPC.AgentSkillSummary)
    /// Opens the file browser on a directory of the tree the agent starts
    /// in; an empty path is its root.
    case filesOpened(path: String)
    case filesLoaded(path: String, IPC.FileListResponse?, failure: String?)
    case filesClosed
    /// A file or folder picked in the browser, by its path relative to the
    /// directory the agent starts in.
    case fileAttached(String)
    case sendTapped
    /// The Mac created the new worktree; the launch into it may still fail.
    case worktreeCreated(projectID: String, worktreeID: String)
    case launched(Launch)
    /// The scene that sent navigated to `lastLaunch`.
    case launchHandled
    case sendFailed(RemoteFailure)
    case reset
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.date.now) var now

  var body: some Reducer<State, Action> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding:
        state.errorMessage = nil
        return .none

      case .loadProfiles:
        let list = remoteClient.listProfiles
        return .run { send in
          await send(.profilesLoaded(try await list()))
        } catch: { error, send in
          await send(.profilesFailed(RemoteFailure(error)))
        }

      case .profilesLoaded(let profiles):
        state.profiles = profiles.filter { $0.isEnabled && $0.isInstalled != false }
        if let id = state.profileID, !state.profiles.contains(where: { $0.id == id }) {
          state.profileID = nil
        }
        return .none

      case .profilesFailed(let failure):
        state.errorMessage = failure.message
        return .none

      case .profileSelected(let id):
        state.profileID = id
        return .none

      case .targetSelected(let target):
        let projectChanged = state.target?.projectID != target.projectID
        state.target = target
        state.errorMessage = nil
        if projectChanged {
          // Another project's branches and defaults say nothing here.
          state.options = nil
          state.optionsProjectID = nil
          state.isLoadingOptions = false
          state.baseRef = ""
          return .cancel(id: CancelID.options)
        }
        return .none

      case .loadOptions:
        guard let projectID = state.target?.projectID, state.isConnectionLive,
          projectID != state.optionsProjectID
        else { return .none }
        state.optionsProjectID = projectID
        state.isLoadingOptions = true
        let load = remoteClient.worktreeOptions
        return .run { send in
          // A Mac from before the method, or a failed read: the page works
          // without the form.
          await send(.optionsLoaded(projectID: projectID, try? await load(projectID)))
        }
        .cancellable(id: CancelID.options, cancelInFlight: true)

      case .optionsLoaded(let projectID, let options):
        guard projectID == state.optionsProjectID else { return .none }
        state.isLoadingOptions = false
        state.options = options
        if let options {
          state.fetchOrigin = options.fetchOrigin
          state.copyIgnored = options.supportsCopy && options.copyIgnored
          state.copyUntracked = options.supportsCopy && options.copyUntracked
        } else {
          // Not kept as loaded: the next open tries again.
          state.optionsProjectID = nil
        }
        return .none

      case .loadSkills:
        guard let query = state.wantedSkills, state.isConnectionLive else {
          state.skills = nil
          state.skillsQuery = nil
          return .cancel(id: CancelID.skills)
        }
        guard query != state.skillsQuery else { return .none }
        // Another agent's or directory's skills must not complete here.
        state.skills = nil
        state.skillsQuery = query
        let load = remoteClient.listSkills
        return .run { send in
          // A Mac from before the method, or a failed read: no completion.
          await send(.skillsLoaded(query, try? await load(query)))
        }
        .cancellable(id: CancelID.skills, cancelInFlight: true)

      case .skillsLoaded(let query, let skills):
        guard query == state.skillsQuery else { return .none }
        state.skills = skills
        // Not kept as loaded: the next change of the page tries again.
        if skills == nil { state.skillsQuery = nil }
        return .none

      case .skillsTapped:
        guard let skills = state.skills, let prefix = skills.callPrefix, state.typedSkill == nil else {
          return .none
        }
        state.prompt = ComposerSkills.insertingPrefix(prefix, into: state.prompt, leadingOnly: skills.leadingOnly)
        return .none

      case .skillPicked(let skill):
        guard let typed = state.typedSkill else { return .none }
        state.prompt = ComposerSkills.completing(state.prompt, typed: typed, with: skill)
        return .none

      case .filesOpened(let path):
        guard let target = state.target else { return .none }
        // The old directory's rows must not stay under the new title.
        state.files = FileBrowser(path: path)
        // A worktree the Mac creates first has no files yet: the main
        // checkout stands in. The paths are relative, so they hold in the
        // new worktree for every tracked file.
        let worktreeID: String? = if case .worktree(_, let id) = target { id } else { nil }
        let list = remoteClient.listFiles
        return .run { send in
          await send(.filesLoaded(path: path, try await list(target.projectID, worktreeID, path), failure: nil))
        } catch: { error, send in
          await send(.filesLoaded(path: path, nil, failure: RemoteFailure(error).message))
        }
        .cancellable(id: CancelID.files, cancelInFlight: true)

      case .filesLoaded(let path, let listing, let failure):
        guard state.files?.path == path else { return .none }
        state.files?.listing = listing
        state.files?.failure = failure
        return .none

      case .filesClosed:
        state.files = nil
        return .cancel(id: CancelID.files)

      case .fileAttached(let path):
        state.files = nil
        state.prompt = ComposerAttachment.inserting(path, into: state.prompt)
        return .cancel(id: CancelID.files)

      case .sendTapped:
        state.lastLaunch = nil
        guard state.canSend, let target = state.target, let profile = state.profile else { return .none }
        state.isSending = true
        state.errorMessage = nil
        // An agent that cannot take a kickoff prompt starts bare.
        let prompt = profile.supportsPrompt && !state.trimmedPrompt.isEmpty ? state.trimmedPrompt : nil
        // Resolved here, not in the effect: the branch name reads the clock
        // only when a worktree is actually created.
        let destination: Destination
        switch target {
        case .worktree(_, let id):
          destination = .existing(worktreeID: id)
        case .newWorktree(let projectID):
          let baseRef = state.baseRef.trimmingCharacters(in: .whitespacesAndNewlines)
          destination = .create(
            projectID: projectID,
            spec: state.spec(branch: state.resolvedBranch(now: now), baseRef: baseRef.isEmpty ? nil : baseRef))
        case .branch(let projectID, let ref):
          let checkout = Self.checkout(ref, locals: state.options?.localBranches ?? [])
          destination = .create(
            projectID: projectID, spec: state.spec(branch: checkout.branch, baseRef: checkout.baseRef))
        }
        let remote = remoteClient
        return .run { send in
          let worktreeID: String
          switch destination {
          case .existing(let id):
            worktreeID = id
          case .create(let projectID, let spec):
            worktreeID = try await remote.createWorktree(projectID, spec)
            await send(.worktreeCreated(projectID: projectID, worktreeID: worktreeID))
          }
          let paneID = try await remote.launchAgent(target.projectID, worktreeID, profile.id.uuidString, prompt)
          await send(.launched(Launch(worktreeID: worktreeID, paneID: paneID)))
        } catch: { error, send in
          await send(.sendFailed(RemoteFailure(error)))
        }

      case .worktreeCreated(let projectID, let worktreeID):
        // From here on the send targets the worktree that now exists, so a
        // retry after a failed launch does not create a second one. It is
        // also the natural target for a follow-up.
        if let target = state.target, target.createsWorktree, target.projectID == projectID {
          state.target = .worktree(projectID: projectID, worktreeID: worktreeID)
          state.branch = ""
          state.baseRef = ""
          // The branch lists are now one branch behind.
          state.options = nil
          state.optionsProjectID = nil
        }
        return .none

      case .launched(let launch):
        state.isSending = false
        state.prompt = ""
        state.branch = ""
        state.baseRef = ""
        state.lastLaunch = launch
        return .none

      case .launchHandled:
        state.lastLaunch = nil
        return .none

      case .sendFailed(let failure):
        state.isSending = false
        state.errorMessage = failure.message
        return .none

      case .reset:
        // The connection's liveness is not the previous Mac's to reset.
        let isConnectionLive = state.isConnectionLive
        state = State()
        state.isConnectionLive = isConnectionLive
        return .none
      }
    }
  }

  private nonisolated enum CancelID { case options, skills, files }

  /// The branch a ref checks out and what it starts from: a local branch
  /// as it is; a remote-tracking ref (`origin/feature`) as its local
  /// branch, made from the ref when there is none yet.
  static func checkout(_ ref: String, locals: [String]) -> (branch: String, baseRef: String?) {
    if locals.contains(ref) { return (ref, nil) }
    guard let slash = ref.firstIndex(of: "/") else { return (ref, nil) }
    let name = String(ref[ref.index(after: slash)...])
    guard !name.isEmpty else { return (ref, nil) }
    return locals.contains(name) ? (name, nil) : (name, ref)
  }

  /// Where a picked ref sends the agent: the worktree that holds its
  /// branch, else a checkout into a new one.
  static func target(forRef ref: String, in project: IPC.ProjectSummary, locals: [String]) -> Target {
    let branch = checkout(ref, locals: locals).branch
    if let worktree = project.worktrees.first(where: { $0.branch == branch }) {
      return .worktree(projectID: project.id, worktreeID: worktree.id)
    }
    return .branch(projectID: project.id, ref: ref)
  }

  /// Lowercase ASCII words of `text`, first four, joined by hyphens: a
  /// readable, valid git branch component.
  static func slug(_ text: String) -> String {
    let words = text.lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty && $0.allSatisfy(\.isASCII) }
    return words.prefix(4).joined(separator: "-")
  }

  /// `yyyyMMdd-HHmm` in the phone's time zone.
  static func stamp(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(format: "%04d%02d%02d-%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
  }
}
