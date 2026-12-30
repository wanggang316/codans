import CodansCore
import Foundation

extension IPC {
  /// One row of `agent.listProfiles`: the profile as the toolbar Agents
  /// menu would present it, plus what the CLI needs to pick and launch it.
  public struct AgentProfileSummary: Codable, Equatable, Sendable {
    public let id: UUID
    /// User-facing label (`AgentProfile.displayName`).
    public let name: String
    /// `AgentKind.rawValue` of the agent the profile launches.
    public let agent: String
    public let agentName: String
    public let isEnabled: Bool
    /// `nil` when the app has not finished probing the shell for installed
    /// agents; callers must not read that as "missing".
    public let isInstalled: Bool?
    /// Whether the agent can start with a kickoff prompt (and so receive a
    /// handoff).
    public let supportsPrompt: Bool
    /// The exact command a launch types into the pane.
    public let command: String

    public init(
      id: UUID,
      name: String,
      agent: String,
      agentName: String,
      isEnabled: Bool,
      isInstalled: Bool?,
      supportsPrompt: Bool,
      command: String
    ) {
      self.id = id
      self.name = name
      self.agent = agent
      self.agentName = agentName
      self.isEnabled = isEnabled
      self.isInstalled = isInstalled
      self.supportsPrompt = supportsPrompt
      self.command = command
    }
  }

  public struct AgentProfileListResponse: Codable, Equatable, Sendable {
    public let profiles: [AgentProfileSummary]

    public init(profiles: [AgentProfileSummary]) {
      self.profiles = profiles
    }
  }

  /// Params for `agent.listSkills`: the Agent Skills the profile's agent
  /// can call when it starts in the target. With `worktreeID` the agent
  /// starts in that worktree. Without it the agent starts in the project's
  /// one directory, or in a worktree that does not exist yet: its tracked
  /// files then come from `sourceRef`, and the copy switches add the main
  /// checkout's ignored and untracked files.
  public struct AgentSkillsRequest: Codable, Equatable, Sendable {
    public let projectID: ProjectID
    /// A profile id or display name, as in `agent.launch`.
    public let profile: String
    public let worktreeID: WorktreeID?
    public let sourceRef: String?
    public let copyIgnored: Bool?
    public let copyUntracked: Bool?

    public init(
      projectID: ProjectID,
      profile: String,
      worktreeID: WorktreeID? = nil,
      sourceRef: String? = nil,
      copyIgnored: Bool? = nil,
      copyUntracked: Bool? = nil
    ) {
      self.projectID = projectID
      self.profile = profile
      self.worktreeID = worktreeID
      self.sourceRef = sourceRef
      self.copyIgnored = copyIgnored
      self.copyUntracked = copyUntracked
    }
  }

  /// One skill of `agent.listSkills`. No path: a paired device needs the
  /// call, not where the skill is on the Mac.
  public struct AgentSkillSummary: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    /// First line of the skill's description.
    public let summary: String?
    /// The text that calls the skill in a prompt (`/name`, `$name`).
    public let call: String

    public var id: String { name }

    public init(name: String, summary: String?, call: String) {
      self.name = name
      self.summary = summary
      self.call = call
    }
  }

  public struct AgentSkillsResponse: Codable, Equatable, Sendable {
    public let skills: [AgentSkillSummary]
    /// The character that starts a skill call. `nil` when the agent has no
    /// verified skill call: `skills` is then empty.
    public let callPrefix: String?
    /// A call runs only as the first token of the prompt.
    public let leadingOnly: Bool
    /// Why the skills could not be read (a remote host did not answer).
    public let failure: String?

    public init(skills: [AgentSkillSummary], callPrefix: String?, leadingOnly: Bool, failure: String? = nil) {
      self.skills = skills
      self.callPrefix = callPrefix
      self.leadingOnly = leadingOnly
      self.failure = failure
    }
  }

  /// Params for `agent.launch`. `profile` names a profile by id or display
  /// name; when absent, `agent` picks the first enabled profile for that
  /// agent (falling back to the agent's bare preset). Placement overrides
  /// are optional — the profile's saved placement applies when both are nil.
  public struct AgentLaunchRequest: Codable, Equatable, Sendable {
    public let projectID: ProjectID
    public let worktreeID: WorktreeID
    public let profile: String?
    public let agent: String?
    public let prompt: String?
    public let target: ScriptTarget?
    public let direction: ScriptSplitDirection?
    /// `false` leaves the user's selection and focus where they are.
    public let focus: Bool

    public init(
      projectID: ProjectID,
      worktreeID: WorktreeID,
      profile: String? = nil,
      agent: String? = nil,
      prompt: String? = nil,
      target: ScriptTarget? = nil,
      direction: ScriptSplitDirection? = nil,
      focus: Bool = true
    ) {
      self.projectID = projectID
      self.worktreeID = worktreeID
      self.profile = profile
      self.agent = agent
      self.prompt = prompt
      self.target = target
      self.direction = direction
      self.focus = focus
    }
  }

  /// Result for `agent.launch`. `tabID` / `paneID` are nil when the launch
  /// typed into the focused pane instead of creating a surface.
  public struct AgentLaunchResponse: Codable, Equatable, Sendable {
    public let profileID: UUID
    public let profileName: String
    public let agent: String
    public let command: String
    public let tabID: TabID?
    public let paneID: PaneID?

    public init(
      profileID: UUID,
      profileName: String,
      agent: String,
      command: String,
      tabID: TabID?,
      paneID: PaneID?
    ) {
      self.profileID = profileID
      self.profileName = profileName
      self.agent = agent
      self.command = command
      self.tabID = tabID
      self.paneID = paneID
    }
  }
}
