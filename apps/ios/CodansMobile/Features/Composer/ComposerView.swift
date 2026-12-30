import CodansIPC
import ComposableArchitecture
import SwiftUI

/// The New Agent page, laid out as the Mac's New Agent dialog: where the
/// agent will start (Mac, project, a new or existing worktree, the new
/// branch and what it starts from) as a column of quiet rows, each a menu,
/// then the message card with the agent menu beside its ink send button.
struct ComposerSheet: View {
  @Bindable var store: StoreOf<ComposerFeature>
  let projects: [IPC.ProjectSummary]
  let macName: String
  let onLaunched: (ComposerFeature.Launch) -> Void

  @Environment(\.dismiss) private var dismiss
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
        .padding(.horizontal, Theme.Space.md)
        .padding(.top, Theme.Space.sm)

      ScrollView {
        context
          .padding(.horizontal, Theme.Space.lg)
          .padding(.top, Theme.Space.sm)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)

      card
        .padding(.horizontal, Theme.Space.sm)
        .padding(.bottom, Theme.Space.xs)
    }
    .background(Color.surface)
    .onAppear { isFocused = true }
    // The Mac's New Worktree form for the project on the page.
    .task(id: OptionsKey(projectID: store.target?.projectID, isLive: store.isConnectionLive)) {
      store.send(.loadOptions)
    }
    .sheet(isPresented: Binding(get: { store.files != nil }, set: { if !$0 { store.send(.filesClosed) } })) {
      fileBrowser
    }
    // The skills of the agent where it would start.
    .task(id: SkillsKey(query: store.state.wantedSkills, isLive: store.isConnectionLive)) {
      store.send(.loadSkills)
    }
  }

  private struct OptionsKey: Equatable {
    let projectID: String?
    let isLive: Bool
  }

  private struct SkillsKey: Equatable {
    let query: SkillQuery?
    let isLive: Bool
  }

  private var header: some View {
    ZStack {
      Text("New Agent")
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Color.ink)
        .accessibilityAddTraits(.isHeader)
      HStack {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.ink)
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("composer-close")
        Spacer()
        if store.target?.createsWorktree == true {
          Button {
            $store.showsWorktreeOptions.wrappedValue.toggle()
          } label: {
            Image(systemName: "switch.2")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(store.showsWorktreeOptions ? Color.onInk : Color.ink)
              .frame(width: 44, height: 44)
              .background(store.showsWorktreeOptions ? Color.ink : Color.clear, in: .circle)
          }
          .buttonStyle(.plain)
          .glassEffect(.regular.interactive(), in: .circle)
          .accessibilityLabel("Worktree Options")
          .accessibilityAddTraits(store.showsWorktreeOptions ? .isSelected : [])
          .accessibilityIdentifier("composer-worktree-options")
        }
      }
    }
  }

  // MARK: - Context rows

  private var project: IPC.ProjectSummary? {
    guard let id = store.target?.projectID else { return nil }
    return projects.first { $0.id == id }
  }

  private var worktree: IPC.WorktreeSummary? {
    guard case .worktree(_, let id) = store.target else { return nil }
    return project?.worktrees.first { $0.id == id }
  }

  private var isNewWorktree: Bool {
    if case .newWorktree = store.target { return true }
    return false
  }

  /// The ref of a branch target.
  private var checkoutRef: String? {
    guard case .branch(_, let ref) = store.target else { return nil }
    return ref
  }

  private var targetTitle: String {
    if isNewWorktree { return "New worktree" }
    return checkoutRef ?? worktree?.name ?? "Choose a worktree"
  }

  private var context: some View {
    VStack(alignment: .leading, spacing: 0) {
      ContextRow(symbol: "laptopcomputer", title: macName)

      Menu {
        ForEach(projects, id: \.id) { project in
          Button(project.name, systemImage: project.glyphSymbol) { select(project) }
        }
      } label: {
        ContextRow(
          symbol: project?.glyphSymbol ?? "folder", tint: project?.glyphTint,
          title: project?.name ?? "Choose a project", isMenu: true)
      }
      .accessibilityIdentifier("composer-project")

      Menu {
        if let project {
          Button {
            store.send(.targetSelected(.newWorktree(projectID: project.id)))
          } label: {
            Label("New Worktree", systemImage: "plus")
          }
          .accessibilityIdentifier("composer-new-worktree")
          Section("Worktrees") {
            ForEach(project.worktrees, id: \.id) { worktree in
              Button(worktree.name) {
                store.send(.targetSelected(.worktree(projectID: project.id, worktreeID: worktree.id)))
              }
            }
          }
          // Branches without a worktree: the Mac checks one out into a new
          // worktree first, as its own dialog does.
          branchSection("Local Branches", refs: store.state.freeLocalBranches, in: project)
          branchSection("Remote Branches", refs: store.state.remoteBranches, in: project)
        }
      } label: {
        ContextRow(symbol: "square.on.square.dashed", title: targetTitle, isMenu: true)
      }
      .disabled(project == nil)
      .accessibilityIdentifier("composer-target")

      if isNewWorktree {
        HStack(spacing: 14) {
          ContextGlyph(asset: "git-branch")
          TextField(store.state.resolvedBranch(now: .now), text: $store.branch)
            .font(.system(size: 17))
            .foregroundStyle(Color.ink)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel("Branch")
            .accessibilityIdentifier("composer-branch")
        }
        .frame(minHeight: 48)
        if let note = store.state.branchNote {
          Text(note)
            .font(.system(size: 13))
            .foregroundStyle(Color.needsInput)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 40)
            .padding(.bottom, Theme.Space.xs)
            .accessibilityIdentifier("composer-branch-note")
        }
        if store.showsWorktreeOptions {
          baseRefRow
          optionSwitches
        }
      } else if checkoutRef != nil {
        if store.showsWorktreeOptions { optionSwitches }
      } else if let branch = worktree?.branch, branch != worktree?.name {
        // Most worktrees are named after their branch; repeating it adds
        // a row that says nothing.
        ContextRow(asset: "git-branch", title: branch)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func branchSection(_ title: String, refs: [String], in project: IPC.ProjectSummary) -> some View {
    if !refs.isEmpty {
      Section(title) {
        ForEach(refs, id: \.self) { ref in
          Button(ref) {
            store.send(
              .targetSelected(
                ComposerFeature.target(forRef: ref, in: project, locals: store.options?.localBranches ?? [])))
          }
        }
      }
    }
  }

  /// What the new branch starts from: a menu of the Mac's refs, or a typed
  /// ref for a Mac that sent no form.
  private var baseRefRow: some View {
    HStack(spacing: 14) {
      ContextGlyph(symbol: "arrow.turn.down.right")
      Text("Base")
        .font(.system(size: 17))
        .foregroundStyle(Color.inkSecondary)
      if store.isLoadingOptions {
        ProgressView().controlSize(.small)
      } else if let options = store.options, !options.baseRefs.isEmpty {
        Menu {
          ForEach(options.baseRefs, id: \.self) { ref in
            Button {
              $store.baseRef.wrappedValue = ref
            } label: {
              if ref == store.state.selectedBaseRef {
                Label(ref, systemImage: "checkmark")
              } else {
                Text(ref)
              }
            }
          }
        } label: {
          HStack(spacing: 6) {
            Text(store.state.selectedBaseRef ?? "HEAD")
              .font(.system(size: 17))
              .foregroundStyle(Color.ink)
              .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(Color.inkTertiary)
              .accessibilityHidden(true)
          }
          .contentShape(.rect)
        }
        .accessibilityLabel("Base ref")
        .accessibilityIdentifier("composer-base-ref")
      } else {
        TextField("Default branch", text: $store.baseRef)
          .font(.system(size: 17))
          .foregroundStyle(Color.ink)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityLabel("Base ref")
          .accessibilityIdentifier("composer-base-ref")
      }
      Spacer(minLength: 0)
    }
    .frame(minHeight: 48)
  }

  /// The Mac form's switches. Without the form there is nothing to show:
  /// the Mac's own settings apply.
  @ViewBuilder
  private var optionSwitches: some View {
    if let options = store.options {
      OptionSwitch(symbol: "arrow.down.circle", title: "Fetch origin first", isOn: $store.fetchOrigin)
        .accessibilityIdentifier("composer-fetch-origin")
      // Copying is local to the Mac: a project on another host has none.
      if options.supportsCopy {
        OptionSwitch(symbol: "eye.slash", title: "Copy ignored files", isOn: $store.copyIgnored)
          .accessibilityIdentifier("composer-copy-ignored")
        OptionSwitch(symbol: "doc.badge.plus", title: "Copy untracked files", isOn: $store.copyUntracked)
          .accessibilityIdentifier("composer-copy-untracked")
      }
    }
  }

  /// Switching project keeps the kind of target: a new worktree stays a new
  /// worktree, an existing one lands on the project's own selection.
  private func select(_ project: IPC.ProjectSummary) {
    if isNewWorktree || project.worktrees.isEmpty {
      store.send(.targetSelected(.newWorktree(projectID: project.id)))
      return
    }
    let worktree = project.worktrees.first { $0.id == project.selectedWorktreeID } ?? project.worktrees[0]
    store.send(.targetSelected(.worktree(projectID: project.id, worktreeID: worktree.id)))
  }

  // MARK: - Card

  private var card: some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      skillList
      TextField(promptPlaceholder, text: $store.prompt, axis: .vertical)
        .font(.system(size: 17))
        .lineLimit(1...8)
        .focused($isFocused)
        .disabled(store.profile?.supportsPrompt == false)
        .accessibilityIdentifier("composer-prompt")
      if let message = store.errorMessage {
        Label(message, systemImage: "exclamationmark.circle")
          .font(.system(size: 13))
          .foregroundStyle(Color.failure)
          .accessibilityIdentifier("composer-error")
      } else if !store.isConnectionLive {
        Text("Waiting for \(macName) to connect…")
          .font(.system(size: 13))
          .foregroundStyle(Color.inkSecondary)
      }
      HStack(spacing: Theme.Space.sm) {
        agentMenu
        if store.state.offersSkills {
          Button {
            store.send(.skillsTapped)
            isFocused = true
          } label: {
            Image(systemName: "bolt")
              .font(.system(size: 15, weight: .regular))
              .foregroundStyle(Color.ink)
              .frame(width: 36, height: 36)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Skills")
          .accessibilityIdentifier("composer-skills")
        }
        if canAttach {
          Button {
            store.send(.filesOpened(path: ""))
          } label: {
            Image(systemName: "paperclip")
              .font(.system(size: 15, weight: .regular))
              .foregroundStyle(Color.ink)
              .frame(width: 36, height: 36)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Attach File")
          .accessibilityIdentifier("composer-attach")
        }
        Spacer(minLength: Theme.Space.xs)
        PrimaryCircleButton(isEnabled: store.canSend, isBusy: store.isSending, size: 40, action: send)
          .accessibilityLabel("Start Agent")
          .accessibilityIdentifier("composer-send")
      }
    }
    .padding(.horizontal, Theme.Space.md)
    .padding(.top, 14)
    .padding(.bottom, 10)
    .background(Color.surfaceElevated, in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(Color.hairline)
    }
    .shadow(color: .black.opacity(0.06), radius: 16, y: 4)
  }

  /// The skills the call at the end of the prompt lists. A tap puts the
  /// skill's call in its place.
  @ViewBuilder
  private var skillList: some View {
    let matches = store.state.skillMatches
    if !matches.isEmpty {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(matches) { skill in
            Button {
              store.send(.skillPicked(skill))
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(skill.call)
                  .font(.system(size: 15, weight: .medium))
                  .foregroundStyle(Color.ink)
                  .lineLimit(1)
                if let summary = skill.summary {
                  Text(summary)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.inkSecondary)
                    .lineLimit(1)
                }
              }
              .frame(maxWidth: .infinity, minHeight: Self.skillRowHeight, maxHeight: Self.skillRowHeight, alignment: .leading)
              .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer-skill-\(skill.name)")
          }
        }
      }
      // A scroll view takes all it is offered: size it to its rows, four
      // at most, so a short list does not push the prompt down.
      .frame(height: Self.skillRowHeight * min(CGFloat(matches.count), 4))
      .scrollBounceBehavior(.basedOnSize)
      .overlay(alignment: .bottom) {
        Rectangle().fill(Color.hairline).frame(height: 1)
      }
      .accessibilityIdentifier("composer-skill-list")
    }
  }

  private static let skillRowHeight: CGFloat = 46

  /// A path goes into a prompt, and the Mac lists files only of a project
  /// on its own disk.
  private var canAttach: Bool {
    guard let project, store.isConnectionLive else { return false }
    return !project.isRemote && store.profile?.supportsPrompt == true
  }

  @ViewBuilder
  private var fileBrowser: some View {
    if let files = store.files {
      FileBrowserSheet(
        rootName: worktree?.name ?? project?.name ?? "Files", browser: files,
        onOpen: { store.send(.filesOpened(path: $0)) }, onPick: { store.send(.fileAttached($0)) },
        onClose: { store.send(.filesClosed) }
      )
      .presentationDetents([.medium, .large])
    }
  }

  /// The agent, beside Send as in the Mac's dialog.
  private var agentMenu: some View {
    Menu {
      ForEach(store.profiles, id: \.id) { profile in
        Button {
          store.send(.profileSelected(profile.id))
        } label: {
          if profile.id == store.profile?.id {
            Label(profile.name, systemImage: "checkmark")
          } else {
            Text(profile.name)
          }
        }
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "sparkles")
          .font(.system(size: 15, weight: .regular))
          .accessibilityHidden(true)
        Text(store.profile?.name ?? "No agent profiles")
          .font(.system(size: 15, weight: .medium))
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(Color.inkTertiary)
          .accessibilityHidden(true)
      }
      .foregroundStyle(Color.ink)
      .frame(height: 36)
      .contentShape(.rect)
    }
    .disabled(store.profiles.isEmpty)
    .accessibilityLabel("Agent")
    .accessibilityIdentifier("composer-profile")
  }

  private func send() {
    Task {
      await store.send(.sendTapped).finish()
      // `sendTapped` cleared any earlier result, so this is this send's.
      if let launch = store.lastLaunch {
        store.send(.launchHandled)
        isFocused = false
        onLaunched(launch)
      }
    }
  }

  private var promptPlaceholder: String {
    guard let profile = store.profile else { return "Ask an agent" }
    return profile.supportsPrompt ? "Ask \(profile.agentName)" : "Start \(profile.agentName) (takes no message)"
  }
}

private struct ContextGlyph: View {
  var symbol = ""
  /// One of the Mac's own marks from the asset catalog, in place of a symbol.
  var asset: String?
  var tint: Color?

  var body: some View {
    image
      .foregroundStyle(tint ?? Color.inkSecondary)
      .frame(width: 26)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private var image: some View {
    if let asset {
      Image(asset)
        .renderingMode(.template)
        .resizable()
        .scaledToFit()
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    } else {
      Image(systemName: symbol)
        .font(.system(size: 18, weight: .regular))
        .accessibilityHidden(true)
    }
  }
}

private struct OptionSwitch: View {
  let symbol: String
  let title: String
  @Binding var isOn: Bool

  var body: some View {
    HStack(spacing: 14) {
      ContextGlyph(symbol: symbol)
      Toggle(title, isOn: $isOn)
        .font(.system(size: 17))
        .foregroundStyle(Color.ink)
        .tint(Color.working)
    }
    .frame(minHeight: 48)
  }
}

private struct ContextRow: View {
  var symbol = ""
  var asset: String?
  /// A project's own color; nil keeps the row's plain tint.
  var tint: Color?
  let title: String
  var isMenu = false

  var body: some View {
    HStack(spacing: 14) {
      ContextGlyph(symbol: symbol, asset: asset, tint: tint)
      Text(title)
        .font(.system(size: 17))
        .foregroundStyle(Color.ink)
        .lineLimit(1)
      if isMenu {
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.inkTertiary)
          .accessibilityHidden(true)
      }
      Spacer(minLength: 0)
    }
    .frame(minHeight: 48)
    .contentShape(.rect)
  }
}
