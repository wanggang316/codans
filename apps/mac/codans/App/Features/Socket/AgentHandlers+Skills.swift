import CodansCore
import CodansIPC
import Foundation

extension AgentHandlers {
  /// `agent.listSkills`: the skills the New Agent dialog completes for the
  /// same profile and target, for a client that cannot read the Mac's
  /// files. The scan is the dialog's own (`AgentSkillClient`).
  func listSkills(_ request: IPC.AgentSkillsRequest) async throws -> IPC.AgentSkillsResponse {
    guard let project = hierarchy.snapshot().projects.first(where: { $0.id == request.projectID }) else {
      throw IPCError.notFound(kind: "project", id: request.projectID.description)
    }
    let profile = try AgentProfileSelector.resolveLaunchable(
      selector: request.profile, agentToken: nil, in: settings.settings.agents)
    let location = profile.descriptor.skillLocation
    let style = location.invocationStyle
    let leadingOnly = location.invocationPosition == .leading
    guard let prefix = style.prefix else {
      return IPC.AgentSkillsResponse(skills: [], callPrefix: nil, leadingOnly: leadingOnly)
    }

    var projectStart: URL?
    var newWorktree: NewWorktreeSource?
    if let worktreeID = request.worktreeID {
      guard let worktree = project.worktrees.first(where: { $0.id == worktreeID && !$0.archived }) else {
        throw IPCError.notFound(kind: "worktree", id: worktreeID.description)
      }
      let url = URL(fileURLWithPath: worktree.path, isDirectory: true)
      // A remote project's path is on its host: do not resolve it here.
      projectStart = project.isOnThisMac ? url.standardizedFileURL : url
    } else {
      projectStart = SkillLocationResolver.projectStartDirectory(in: project, branch: nil)
      if SkillLocationResolver.createsWorktree(in: project, branch: nil) {
        newWorktree = NewWorktreeSource(
          ref: request.sourceRef, copyIgnored: request.copyIgnored ?? false,
          copyUntracked: request.copyUntracked ?? false)
      }
    }

    let entries: [AgentSkillEntry]
    var failure: String?
    if project.isOnThisMac {
      entries = await skillClient.load(SkillLaunch(profile: profile), projectStart, newWorktree)
    } else if let host = project.remoteHost {
      let result = await skillClient.loadRemote(
        profile, host, projectStart?.path(percentEncoded: false), newWorktree)
      switch result {
      case .success(let skills): entries = skills
      case .failure(let error):
        entries = []
        failure = error.reason
      }
    } else {
      entries = []
      failure = "The host of this remote project is not available"
    }
    return IPC.AgentSkillsResponse(
      skills: entries.compactMap { entry in
        style.token(for: entry.name).map {
          IPC.AgentSkillSummary(name: entry.name, summary: entry.summary, call: $0)
        }
      },
      callPrefix: String(prefix), leadingOnly: leadingOnly, failure: failure)
  }
}
