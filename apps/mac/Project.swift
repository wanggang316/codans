import ProjectDescription

let ghosttyXCFrameworkPath: Path = ".build/ghostty/GhosttyKit.xcframework"
let ghosttyBuildScriptPath: Path = "scripts/build-ghostty.sh"

let ghosttyFingerprintInputScript = """
"${SRCROOT}/\(ghosttyBuildScriptPath.pathString)" --print-fingerprint
"""

// CodansCore / CodansIPC are also linked by the iOS companion (apps/ios), so
// they must stay free of AppKit / Carbon and build for iPhone + iPad too.
let sharedDestinations: Destinations = [.mac, .iPhone, .iPad]
let sharedDeploymentTargets: DeploymentTargets = .multiplatform(iOS: "26.0", macOS: "14.0")

let project = Project(
  name: "codans",
  settings: .settings(
    base: [
      // Debug uses Automatic signing for contributors without a
      // Developer ID. Release archives drive signing via xcodebuild
      // command-line build settings (see scripts/release.sh —
      // CODE_SIGN_STYLE=Manual etc. passed at invocation time), which
      // outrank anything set here.
      "CODE_SIGN_STYLE": "Automatic",
      // File name the CLI is embedded under (`Contents/Resources/bin/<name>`)
      // and installed as. Mirrors `BuildChannel.slug` in CodansCore: a
      // development build's CLI is `codans-dev`, so looking that name up on
      // a pane's PATH can only ever find a development build, however the
      // shell reorders PATH. `CLIBundleLocator` expects the same name.
      "CODANS_CLI_NAME[config=Debug]": "codans-dev",
      "CODANS_CLI_NAME[config=Release]": "codans",
      "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
      "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
      "SWIFT_VERSION": "6.0",
    ],
    configurations: [
      .debug(name: .debug, xcconfig: "Configurations/Project.xcconfig"),
      .release(name: .release, xcconfig: "Configurations/Project.xcconfig"),
    ],
    defaultSettings: .essential
  ),
  targets: [
    // Shared domain types. Zero internal deps. Consumed by app + CLI + iOS companion.
    .target(
      name: "CodansCore",
      destinations: sharedDestinations,
      product: .staticFramework,
      bundleId: "com.gumpw.codans.core",
      deploymentTargets: sharedDeploymentTargets,
      infoPlist: .default,
      buildableFolders: [
        "CodansCore",
        "CodansCore/Agents",
        "CodansCore/GitPlatform",
        "CodansCore/Notifications",
        "CodansCore/Shortcuts",
        "CodansCore/Shortcuts/ConflictDetectors",
        "CodansCore/StatusBar",
        "CodansCore/Workflow",
      ],
      dependencies: [.external(name: "Yams")],
      settings: .settings(
        base: ["SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated"],
        defaultSettings: .essential
      )
    ),

    // CodansCore unit tests. Links CodansIPC so IPC codable tests can
    // live here too, avoiding a dedicated CodansIPCTests target.
    .target(
      name: "CodansCoreTests",
      destinations: .macOS,
      product: .unitTests,
      bundleId: "com.gumpw.codans.core-tests",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: [
        "CodansCoreTests",
        "CodansCoreTests/IPC",
        "CodansCoreTests/GitPlatformTests",
        "CodansCoreTests/Shortcuts",
      ],
      dependencies: [
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
      ],
      settings: .settings(
        base: [
          "CODE_SIGNING_ALLOWED": "NO",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),

    // JSON-RPC wire protocol. Consumed by app + CLI + iOS companion.
    .target(
      name: "CodansIPC",
      destinations: sharedDestinations,
      product: .staticFramework,
      bundleId: "com.gumpw.codans.ipc",
      deploymentTargets: sharedDeploymentTargets,
      infoPlist: .default,
      buildableFolders: ["CodansIPC", "CodansIPC/WireTypes"],
      dependencies: [.target(name: "CodansCore")],
      settings: .settings(
        base: ["SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated"],
        defaultSettings: .essential
      )
    ),

    // LAN remote-access plumbing shared by the Mac gateway and the iOS
    // companion: pairing payload, TLS-PSK parameters, NWConnection transport,
    // long-lived multiplexed RPC client. Network + Security only, no UI.
    .target(
      name: "CodansRemote",
      destinations: sharedDestinations,
      product: .staticFramework,
      bundleId: "com.gumpw.codans.remote",
      deploymentTargets: sharedDeploymentTargets,
      infoPlist: .default,
      buildableFolders: ["CodansRemote"],
      dependencies: [
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
      ],
      settings: .settings(
        base: ["SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated"],
        defaultSettings: .essential
      )
    ),

    // CodansRemote unit tests. Hostless; the TLS-PSK tests run a real
    // NWListener / NWConnection pair on 127.0.0.1.
    .target(
      name: "CodansRemoteTests",
      destinations: .macOS,
      product: .unitTests,
      bundleId: "com.gumpw.codans.remote-tests",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: ["CodansRemoteTests"],
      dependencies: [
        .target(name: "CodansRemote"),
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
      ],
      settings: .settings(
        base: [
          "CODE_SIGNING_ALLOWED": "NO",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),

    // Ghostty foreign build. Produces GhosttyKit.xcframework from ThirdParty/ghostty.
    .foreignBuild(
      name: "GhosttyKit",
      destinations: .macOS,
      script: """
        "${SRCROOT}/\(ghosttyBuildScriptPath.pathString)"
        """,
      inputs: [
        .file("../../mise.toml"),
        .file(ghosttyBuildScriptPath),
        .script(ghosttyFingerprintInputScript),
      ],
      output: .xcframework(path: ghosttyXCFrameworkPath, linking: .static)
    ),

    // CodansKit: shared CLI library — Transport / RPCClient / Renderer /
    // ExitCode / SocketDiscovery. The codans binary is a thin wrapper;
    // future CLI extensions link into CodansKit rather than the binary.
    .target(
      name: "CodansKit",
      destinations: .macOS,
      product: .staticFramework,
      bundleId: "com.gumpw.codans.cli-kit",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: [
        "CodansKit",
        "CodansKit/Transport",
        "CodansKit/Render",
      ],
      dependencies: [
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
        .external(name: "ArgumentParser"),
      ],
      settings: .settings(
        base: ["SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated"],
        defaultSettings: .essential
      )
    ),

    // CodansKit unit tests. Headless — uses InMemoryTransport, does not
    // reach into the Codans app target.
    .target(
      name: "CodansKitTests",
      destinations: .macOS,
      product: .unitTests,
      bundleId: "com.gumpw.codans.cli-kit-tests",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: ["CodansKitTests"],
      dependencies: [
        .target(name: "CodansKit"),
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
      ],
      settings: .settings(
        base: [
          "CODE_SIGNING_ALLOWED": "NO",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),

    // codans CLI binary. Thin wrapper around CodansKit — Runtime / Git
    // are intentionally off-limits per architecture dep rules. Isolation
    // default is `nonisolated` to match the ArgumentParser command
    // conventions (commands run off the main actor). Target is named
    // `codans-cli` to stay distinct from the `Codans` app target; the
    // emitted binary's PRODUCT_NAME is `codans`.
    .target(
      name: "codans-cli",
      destinations: .macOS,
      product: .commandLineTool,
      bundleId: "com.gumpw.codans.cli",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: ["codans-cli", "codans-cli/Commands"],
      dependencies: [
        .target(name: "CodansKit"),
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
        .external(name: "ArgumentParser"),
      ],
      settings: .settings(
        base: [
          // Debug skips signing so contributors without a Developer ID
          // can build the CLI. Release archives override signing via
          // xcodebuild command-line build settings (release.sh) which
          // win over anything Tuist injects here. Hardened Runtime is
          // mandatory for notarization on the embedded codans — set it on
          // the target so it's part of the project, not the cmdline.
          "CODE_SIGNING_ALLOWED[config=Debug]": "NO",
          "ENABLE_HARDENED_RUNTIME[config=Release]": "YES",
          "PRODUCT_NAME": "codans",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),

    // Mac app. Runtime / Process / Git / GitPlatform are in-app modules (subfolders, not separate targets).
    // codans-cli is a dependency so app builds produce the CLI binary alongside the .app bundle.
    .target(
      name: "Codans",
      destinations: .macOS,
      product: .app,
      productName: "Codans",
      bundleId: "com.gumpw.codans",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .file(path: "Configurations/mac-Info.plist"),
      buildableFolders: [
        "codans/App",
        "codans/App/Features/Socket",
        "codans/App/Features/Socket/handlers",
        "codans/App/Features/GitPlatform",
        "codans/App/Features/GitPlatform/Theme",
        "codans/App/Features/GitPlatform/Views",
        "codans/Runtime",
        "codans/Process",
        "codans/Git",
        "codans/GitPlatform",
        "codans/GitPlatform/GitHub",
      ],
      entitlements: .file(path: "Configurations/codans.entitlements"),
      // git-wt submodule wiring. Pre-script fails the build cleanly when
      // the submodule is not checked out; post-script copies only the `wt`
      // file into Resources/git-wt/wt so Bundle.main.url(forResource:
      // "wt", subdirectory: "git-wt") resolves at runtime.
      scripts: [
        .pre(
          script: "\"${SRCROOT}/scripts/verify-git-wt.sh\"",
          name: "Verify git-wt",
          basedOnDependencyAnalysis: false
        ),
        // Published agent skills (`skills/<id>/SKILL.md` at the repo root)
        // ride along under Resources/skills so `codans skill install` can
        // link the copy that matches this app.
        .post(
          script: "\"${SRCROOT}/scripts/embed-skills.sh\"",
          name: "Embed skills",
          inputPaths: [
            "$(SRCROOT)/../../skills/codans-cli/SKILL.md",
            "$(SRCROOT)/../../skills/codans-workflow/SKILL.md",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/skills/codans-cli/SKILL.md",
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/skills/codans-workflow/SKILL.md",
          ],
          basedOnDependencyAnalysis: false
        ),
        // Built-in workflows (`workflows/<id>.workflow.yaml` at the repo
        // root) ride along under Resources/workflows as the bundle scope
        // of workflow discovery.
        .post(
          script: "\"${SRCROOT}/scripts/embed-workflows.sh\"",
          name: "Embed workflows",
          inputPaths: [
            "$(SRCROOT)/../../workflows/review-loop.workflow.yaml",
            "$(SRCROOT)/../../workflows/handoff.workflow.yaml",
            "$(SRCROOT)/../../workflows/advisor.workflow.yaml",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/workflows/review-loop.workflow.yaml",
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/workflows/handoff.workflow.yaml",
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/workflows/advisor.workflow.yaml",
          ],
          basedOnDependencyAnalysis: false
        ),
        .post(
          script: "\"${SRCROOT}/scripts/embed-git-wt.sh\"",
          name: "Embed git-wt",
          inputPaths: [
            "$(SRCROOT)/ThirdParty/git-wt/wt",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/git-wt/wt",
          ],
          basedOnDependencyAnalysis: false
        ),
        // codans CLI embedding. Copies the codans binary built by its sibling
        // target into Resources/bin/$(CODANS_CLI_NAME) so the app can ship a
        // single self-contained .app, the installer has a stable inside-bundle
        // path to symlink from /usr/local/bin, and every pane can reach its
        // own app's CLI by that name through PATH.
        .post(
          script: "\"${SRCROOT}/scripts/embed-codans.sh\"",
          name: "Embed codans",
          inputPaths: [
            "$(CONFIGURATION_BUILD_DIR)/codans",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/bin/$(CODANS_CLI_NAME)",
          ],
          basedOnDependencyAnalysis: true
        ),
        // zmx pane-resume daemon embedding. The zmx binary is built by
        // the Makefile's build-zmx prerequisite (out-of-band from Tuist,
        // since it's a vendored Zig build) and lives at
        // .build/zmx/bin/zmx. This script copies it alongside codans under
        // Resources/bin so the running app can spawn it from a stable
        // inside-bundle path. Both embed scripts write into Resources/bin,
        // so neither may wipe it: dependency analysis can skip this phase
        // while "Embed codans" re-runs.
        .post(
          script: "\"${SRCROOT}/scripts/embed-zmx.sh\"",
          name: "Embed zmx",
          inputPaths: [
            "$(SRCROOT)/.build/zmx/bin/zmx",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/bin/zmx",
          ],
          basedOnDependencyAnalysis: true
        ),
        // Ghostty resources: themes (~480 files), shaders, shell-
        // integration scripts, and the xterm-ghostty terminfo
        // database. libghostty resolves these at runtime via the host
        // app's Bundle resourcePath; without them the Settings → Theme
        // picker fails ("not found") and shells under the embedded
        // terminal lose backspace / arrow-key handling because TERM=
        // xterm-ghostty has no terminfo entry to look up. The
        // outputPaths declarations are load-bearing in archive builds:
        // xcodebuild's install phase only copies BuildProducts paths
        // that are declared as build-phase outputs, so a script that
        // writes to Resources/ but doesn't list those entries gets
        // its outputs silently dropped during the install copy
        // (Debug builds skip the install phase entirely, so the
        // problem is invisible until you ship a Release archive).
        .post(
          script: "\"${SRCROOT}/scripts/embed-ghostty-resources.sh\"",
          name: "Embed Ghostty Resources",
          inputPaths: [
            "$(SRCROOT)/.build/ghostty/share/ghostty",
            "$(SRCROOT)/.build/ghostty/share/terminfo",
          ],
          outputPaths: [
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/ghostty",
            "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/terminfo",
          ],
          basedOnDependencyAnalysis: false
        ),
      ],
      dependencies: [
        .target(name: "CodansCore"),
        .target(name: "CodansIPC"),
        .target(name: "CodansRemote"),
        .target(name: "codans-cli"),
        .target(name: "CodansKit"),
        .target(name: "GhosttyKit"),
        .external(name: "ComposableArchitecture"),
        .external(name: "DiffViewKit"),
        .external(name: "Sparkle"),
        .external(name: "Sentry"),
      ],
      settings: .settings(
        base: [
          "ENABLE_HARDENED_RUNTIME": "YES",
          "OTHER_LDFLAGS": "$(inherited) -lc++ -framework Carbon -framework Metal -framework MetalKit -framework CoreText -framework QuartzCore",
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        ],
        defaultSettings: .essential
      )
    ),

    // Codans app unit tests (Runtime + App integration tests).
    .target(
      name: "CodansTests",
      destinations: .macOS,
      product: .unitTests,
      bundleId: "com.gumpw.codans.mac-tests",
      deploymentTargets: .macOS("14.0"),
      infoPlist: .default,
      buildableFolders: [
        "codans/Tests",
        "codans/Tests/Socket",
        "codans/Tests/Harness",
        "codans/Tests/Integration",
        "codans/Tests/GitPlatformTests",
        "codans/Tests/StatusBarTests",
        "codans/Tests/Shortcuts",
      ],
      dependencies: [
        .target(name: "Codans"),
        .target(name: "CodansKit"),
        .external(name: "SnapshotTesting"),
      ],
      settings: .settings(
        base: [
          "CODE_SIGNING_ALLOWED": "NO",
          // `@testable import Codans` failed to build this app-hosted test
          // bundle ("Unable to find module dependency: 'Codans'" / "no such
          // module 'Codans'"). Root cause: a `.framework` product self-
          // advertises its Swift module inside `X.framework/Modules/`, which
          // the loader finds via the framework search path (this is why the
          // framework-hosted CodansCoreTests works). An `.app` product does
          // NOT export a loader-discoverable module into the products dir, so
          // the test target — which links the app only as a TEST_HOST — has
          // no import search path that reaches the app's emitted swiftmodule.
          // The app already emits a testable `Codans.swiftmodule` into its own
          // intermediate build dir; add that dir to the test target's Swift
          // import search so the testable import resolves. Verified via
          // -Rmodule-loading: with this path the loader loads module 'Codans';
          // without it, it never even attempts to.
          "SWIFT_INCLUDE_PATHS": "$(PROJECT_TEMP_DIR)/$(CONFIGURATION)$(EFFECTIVE_PLATFORM_NAME)/Codans.build/Objects-normal/$(NATIVE_ARCH)",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),
  ],
  additionalFiles: [
    "Configurations/**",
  ],
  resourceSynthesizers: []
)
