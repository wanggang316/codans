import CodansCore
import Dependencies
import Foundation
import Testing

@testable import Codans

/// `CommandPaletteItems.build` produces different items depending on
/// selection state and catalog shape. Tests cover each context band.
@MainActor
struct CommandPaletteItemsTests {
  private static let emptyCatalog = Catalog()
  private static let emptySelection = HierarchySelection.empty

  /// `CommandPaletteItems.build` reads `SettingsWriter.readSnapshotSync` to
  /// surface per-Project scripts. Tests that don't care about scripts wrap
  /// build calls with this empty-settings override so the underlying
  /// `unimplemented` placeholder doesn't trip XCTFail.
  private static func withEmptySettings<R>(_ work: () throws -> R) rethrows -> R {
    try withDependencies {
      $0[SettingsWriter.self].readSnapshotSync = { Settings() }
    } operation: {
      try work()
    }
  }

  // MARK: - App-scope only

  @Test
  func emptyCatalogEmitsOnlyAppItems() {
    // App-scope items now consult settings too (the workflow master switch).
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: Self.emptyCatalog)
    }
    let ids = Set(items.map(\.id))
    #expect(ids.contains("app.open-settings"))
    #expect(ids.contains("app.check-for-updates"))
    #expect(ids.contains("app.quit"))
    #expect(ids.contains("app.refresh-all-projects"))
    #expect(!ids.contains("git.toggle-viewer"))
    #expect(!ids.contains("editor.open-default"))
    #expect(!ids.contains { $0.hasPrefix("pane.") })
    #expect(!ids.contains { $0.hasPrefix("window.") })
  }

  @Test
  func refreshAllProjectsItemIsListedWithoutASelection() throws {
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: Self.emptyCatalog)
    }
    let item = try #require(items.first { $0.id == "app.refresh-all-projects" })
    #expect(item.title == "Refresh All Projects")
    #expect(item.kind == .refreshAllProjects)
    #expect(!item.hiddenWhenQueryEmpty)
  }

  // MARK: - Worktree context

  @Test
  func worktreeSelectedEmitsWorktreeCommands() {
    var catalog = Catalog()
    var project = Project(name: "P", rootPath: "/tmp/p", gitRoot: "/tmp/p")
    let worktree = Worktree(name: "wt", path: "/tmp/p/wt", branch: "main")
    project.worktrees = [worktree]
    catalog.projects = [project]
    let selection = HierarchySelection(
      projectID: project.id, worktreeID: worktree.id
    )
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: selection, catalog: catalog)
    }
    let ids = Set(items.map(\.id))
    #expect(ids.contains("git.toggle-viewer"))
    #expect(ids.contains("editor.open-default"))
    #expect(ids.contains("editor.reveal-in-finder"))
    #expect(ids.contains("worktree.refresh"))
    #expect(ids.contains("worktree.close"))
    // worktree.close is hidden when query is empty.
    let closeItem = items.first { $0.id == "worktree.close" }
    #expect(closeItem?.hiddenWhenQueryEmpty == true)
  }

  @Test
  func editorDescriptorsBecomeOpenInItems() {
    var catalog = Catalog()
    var project = Project(name: "P", rootPath: "/tmp/p", gitRoot: "/tmp/p")
    let worktree = Worktree(name: "wt", path: "/tmp/p/wt", branch: "main")
    project.worktrees = [worktree]
    catalog.projects = [project]
    let selection = HierarchySelection(
      projectID: project.id, worktreeID: worktree.id
    )
    let descriptors = [
      EditorDescriptor(
        id: "vscode",
        displayName: "Visual Studio Code",
        bundleIdentifier: "com.microsoft.VSCode",
        launchMode: .directory,
        appURL: nil,
        alternateBundleIdentifiers: []
      ),
      EditorDescriptor(
        id: "zed",
        displayName: "Zed",
        bundleIdentifier: "dev.zed.Zed",
        launchMode: .directory,
        appURL: nil,
        alternateBundleIdentifiers: []
      ),
    ]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(
        selection: selection, catalog: catalog, editorDescriptors: descriptors
      )
    }
    let ids = Set(items.map(\.id))
    #expect(ids.contains("editor.open.vscode"))
    #expect(ids.contains("editor.open.zed"))
  }

  // MARK: - Worktree switch targets

  /// Every live Worktree except the selected one becomes a switch target.
  /// The visible title is the branch, the subtitle the header's context row,
  /// and the row carries the header identity. `searchText` keeps the Project
  /// name first, the worktree name, and "switch worktree"; the branch is a
  /// search term of its own.
  @Test
  func worktreeSwitchItemsShowTheHeaderIdentity() throws {
    var catalog = Catalog()
    var project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme", color: .purple)
    let selected = Worktree(name: "main", path: "/tmp/acme/main", branch: "main")
    let other = Worktree(name: "feature", path: "/tmp/acme/feature", branch: "feat/login")
    project.worktrees = [selected, other]
    catalog.projects = [project]
    let selection = HierarchySelection(projectID: project.id, worktreeID: selected.id)
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: selection, catalog: catalog)
    }
    let switchItem = try #require(items.first { $0.id == "worktree.select.\(other.id.raw.uuidString)" })
    #expect(switchItem.title == "feat/login")
    #expect(switchItem.subtitle == "feature · Acme")
    #expect(switchItem.searchText == "Acme feature switch worktree")
    #expect(switchItem.searchTerms == ["Acme", "feat/login"])
    let row = try #require(switchItem.worktreeRow)
    #expect(row.worktreeID == other.id)
    #expect(row.identity == WorktreeIdentity(worktree: other, project: project))
    #expect(row.identity.projectColor == .purple)
    #expect(row.snapshot == nil)
    // The selected worktree is never offered as its own switch target.
    #expect(!items.contains { $0.id == "worktree.select.\(selected.id.raw.uuidString)" })
    // No other item draws a worktree row.
    #expect(items.filter { $0.worktreeRow != nil }.count == 1)
  }

  /// The PR snapshot and Git Platform kind read when the palette opens reach
  /// the switch row of their Worktree.
  @Test
  func worktreeSwitchItemsCarryPullRequestState() throws {
    var catalog = Catalog()
    var project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let other = Worktree(name: "feature", path: "/tmp/acme/feature", branch: "feature")
    project.worktrees = [other]
    catalog.projects = [project]
    let snapshot = PullRequestSnapshot(
      number: 6, title: "Login", state: .open, isDraft: false, headRefName: "feature",
      author: "dev", additions: 1, deletions: 0, commitCount: 1,
      url: try #require(URL(string: "https://example.com/6")), updatedAt: Date(timeIntervalSince1970: 0))
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(
        selection: Self.emptySelection, catalog: catalog,
        worktreeStatus: .init(snapshots: [other.id: snapshot], gitPlatformKinds: [other.id: .gitlab]))
    }
    let row = try #require(items.first { $0.id == "worktree.select.\(other.id.raw.uuidString)" }?.worktreeRow)
    #expect(row.snapshot == snapshot)
    #expect(row.gitPlatformKind == .gitlab)
  }

  /// A "switch" query, the branch, and the worktree name still find a switch
  /// item although the row no longer shows the "Switch to Worktree:" prefix.
  @Test
  func worktreeSwitchItemsMatchSwitchAndBranchQueries() throws {
    var catalog = Catalog()
    var project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let other = Worktree(name: "feature", path: "/tmp/acme/feature", branch: "feat/login")
    project.worktrees = [other]
    catalog.projects = [project]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: catalog)
    }
    let item = try #require(items.first { $0.id == "worktree.select.\(other.id.raw.uuidString)" })
    for query in ["switch", "\"switch worktree\"", "\"feat/login\"", "feature", "Acme"] {
      #expect(
        CommandPaletteFuzzyScorer.score(item: item, query: query, recency: [:], now: 0) != nil,
        "query \(query)")
    }
  }

  /// Archived Worktrees are soft-hidden from the sidebar, so they must not
  /// appear as Command Palette switch targets either.
  @Test
  func archivedWorktreesAreNotSwitchTargets() {
    var catalog = Catalog()
    var project = Project(name: "Acme", rootPath: "/tmp/acme", gitRoot: "/tmp/acme")
    let selected = Worktree(name: "main", path: "/tmp/acme/main", branch: "main")
    let archived = Worktree(
      name: "old", path: "/tmp/acme/old", branch: "old", archived: true
    )
    project.worktrees = [selected, archived]
    catalog.projects = [project]
    let selection = HierarchySelection(projectID: project.id, worktreeID: selected.id)
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: selection, catalog: catalog)
    }
    #expect(!items.contains { $0.id == "worktree.select.\(archived.id.raw.uuidString)" })
  }

  /// A Remote Project's switch items carry the host's display authority as
  /// the marker data and as a search term.
  /// Local switch items and every other item carry neither.
  @Test
  func remoteSwitchItemsCarryHostAuthority() {
    var catalog = Catalog()
    var local = Project(name: "linko", rootPath: "/tmp/linko", gitRoot: "/tmp/linko")
    let localMain = Worktree(name: "main", path: "/tmp/linko/main", branch: "main")
    local.worktrees = [localMain]
    var remote = Project(
      name: "linko", rootPath: "/srv/linko", gitRoot: "/srv/linko",
      remoteHost: RemoteHost(alias: "box", username: "dev", port: 2222)
    )
    let remoteMain = Worktree(name: "main", path: "/srv/linko/main", branch: "main")
    remote.worktrees = [remoteMain]
    catalog.projects = [local, remote]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: catalog)
    }
    let remoteItem = items.first { $0.id == "worktree.select.\(remoteMain.id.raw.uuidString)" }
    let localItem = items.first { $0.id == "worktree.select.\(localMain.id.raw.uuidString)" }
    #expect(remoteItem?.remoteAuthority == "dev@box:2222")
    #expect(remoteItem?.searchTerms.contains("dev@box:2222") == true)
    #expect(remoteItem?.title == "main")
    #expect(remoteItem?.worktreeRow?.identity.remoteAuthority == "dev@box:2222")
    #expect(localItem?.remoteAuthority == nil)
    #expect(localItem?.searchTerms.contains("dev@box:2222") == false)
    let others = items.filter { !$0.id.hasPrefix("worktree.select.") }
    #expect(!others.isEmpty)
    #expect(others.allSatisfy { $0.remoteAuthority == nil && $0.sidebarOrder == nil })
  }

  /// Switch items record their sidebar position (Project, then Worktree) so
  /// same-score ties sort in sidebar order.
  @Test
  func switchItemsCarrySidebarOrder() {
    var catalog = Catalog()
    var first = Project(name: "a", rootPath: "/tmp/a", gitRoot: "/tmp/a")
    let a0 = Worktree(name: "zeta", path: "/tmp/a/zeta", branch: "zeta")
    let a1 = Worktree(name: "alpha", path: "/tmp/a/alpha", branch: "alpha")
    first.worktrees = [a0, a1]
    var second = Project(name: "b", rootPath: "/tmp/b", gitRoot: "/tmp/b")
    let b0 = Worktree(name: "main", path: "/tmp/b/main", branch: "main")
    second.worktrees = [b0]
    catalog.projects = [first, second]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: catalog)
    }
    func order(_ worktree: Worktree) -> CommandPaletteItem.SidebarOrder? {
      items.first { $0.id == "worktree.select.\(worktree.id.raw.uuidString)" }?.sidebarOrder
    }
    #expect(order(a0) == .init(project: 0, worktree: 0))
    #expect(order(a1) == .init(project: 0, worktree: 1))
    #expect(order(b0) == .init(project: 1, worktree: 0))
  }

  /// The order key follows the sidebar, not the catalog array: Projects
  /// grouped by Host with This Mac first, then the main checkout, pinned
  /// worktrees, and the rest.
  @Test
  func switchItemsFollowSidebarHostAndWorktreeOrder() {
    let host = HostRecord(address: "box")
    var remote = Project(
      name: "linko", rootPath: "/srv/linko", gitRoot: "/srv/linko",
      hostID: host.id, remoteHost: host.endpoint)
    let remoteMain = Worktree(name: "main", path: "/srv/linko", branch: "main")
    remote.worktrees = [remoteMain]
    var local = Project(name: "linko", rootPath: "/tmp/linko", gitRoot: "/tmp/linko")
    let rest = Worktree(name: "rest", path: "/tmp/linko-rest", branch: "rest")
    let pinned = Worktree(name: "pinned", path: "/tmp/linko-pinned", branch: "pinned", isPinned: true)
    let main = Worktree(name: "main", path: "/tmp/linko", branch: "main")
    local.worktrees = [rest, pinned, main]
    // Catalog order puts the Remote Project first; the sidebar shows This Mac first.
    let catalog = Catalog(projects: [remote, local], hosts: [host])
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(selection: Self.emptySelection, catalog: catalog)
    }
    func order(_ worktree: Worktree) -> CommandPaletteItem.SidebarOrder? {
      items.first { $0.id == "worktree.select.\(worktree.id.raw.uuidString)" }?.sidebarOrder
    }
    #expect(order(main) == .init(project: 0, worktree: 0))
    #expect(order(pinned) == .init(project: 0, worktree: 1))
    #expect(order(rest) == .init(project: 0, worktree: 2))
    #expect(order(remoteMain) == .init(project: 1, worktree: 0))
  }

  // MARK: - Pin / Unpin

  @Test
  func pinItemCarriesTheRegistryCommand() {
    var project = Project(name: "P", rootPath: "/tmp/p", gitRoot: "/tmp/p")
    let worktree = Worktree(name: "wt", path: "/tmp/p-wt", branch: "wt", isPinned: true)
    project.worktrees = [worktree]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(
        selection: HierarchySelection(projectID: project.id, worktreeID: worktree.id),
        catalog: Catalog(projects: [project]))
    }
    let item = items.first { $0.id == "worktree.toggle-pin" }
    #expect(item?.title == "Unpin Worktree")
    #expect(item?.commandID == .toggleCurrentWorktreePinned)
  }

  /// The main checkout cannot be pinned from the sidebar, so the palette omits the item.
  @Test
  func mainCheckoutHasNoPinItem() {
    var project = Project(name: "P", rootPath: "/tmp/p", gitRoot: "/tmp/p")
    let main = Worktree(name: "main", path: "/tmp/p", branch: "main")
    project.worktrees = [main]
    let items = Self.withEmptySettings {
      CommandPaletteItems.build(
        selection: HierarchySelection(projectID: project.id, worktreeID: main.id),
        catalog: Catalog(projects: [project]))
    }
    #expect(!items.contains { $0.id == "worktree.toggle-pin" })
  }

  // MARK: - Focused pane resolution

  @Test
  func resolveFocusedPaneIDReturnsNilWhenNoSelection() {
    let id = CommandPaletteItems.resolveFocusedPaneID(
      selection: Self.emptySelection, catalog: Self.emptyCatalog
    )
    #expect(id == nil)
  }
}
