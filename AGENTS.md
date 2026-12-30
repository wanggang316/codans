# codans

## Quick Start

```bash
# One-time per machine
brew install mise                               # tool version manager; everything below runs through it
xcodebuild -downloadComponent MetalToolchain    # Xcode 26 ships `metal` separately; Ghostty's shader build needs it

# One-time per worktree (fresh clone or `git worktree add`)
mise trust . apps/mac                           # trust mise config for this + apps/mac cwd
make bootstrap                                  # init submodules (ghostty, git-wt) + mise install (tuist/zig/swiftlint/xcbeautify/xcsift)

# Build / run
make mac-generate                               # tuist install + tuist generate (transitively builds Ghostty xcframework)
make mac-build                                  # build codans.app + codans CLI
make mac-run-app                                # build + open the app

# Code hygiene
make mac-lint                                   # swiftlint --quiet
make mac-check                                  # swift-format in-place + lint
```

Multi-worktree tip: `ln -s <main>/apps/mac/.build/ghostty apps/mac/.build/ghostty` avoids re-compiling Ghostty (~3.9 GB, ~20 min first time) in every new worktree. `build-ghostty.sh` primes Zig's cache via curl automatically (Zig 0.15.2's TLS handshake is rejected by Cloudflare on `deps.files.ghostty.org`; the prime step is idempotent and a no-op on cache hits).

Requires Xcode **26 or 27** (pinned via `apps/mac/Tuist.swift: compatibleXcodeVersions`; builds are checked on Xcode 27). Xcode 27 needs Tuist 4.210+, which floors package deployment targets at what the SDK accepts.

On Xcode 26.4+ (27 included), zig 0.15.2 cannot link against the stock macOS SDK; `build-ghostty.sh` / `build-zmx.sh` detect this and point zig at a view of the same SDK whose `.tbd` stubs also list `arm64-macos` (`apps/mac/scripts/xcode-compat/`, cached under `apps/mac/.build/xcode-compat/`). No older SDK is needed. Details: [lessons-learned](docs/lessons-learned/2026-09-17-zig-builds-broke-on-xcode-26-4-and-later.md).

## Architecture Overview

codans is a native macOS app that orchestrates terminals into a four-level hierarchy (Project → Worktree → Tab → Pane) for CLI-agent power users. It ships three co-versioned artifacts — the Mac app, the `codans` CLI, and a published Agent Skill — out of a Tuist-managed monorepo. The runtime is Swift 6 with hybrid TCA + `@Observable`, libghostty embedded via submodule, and JSON-RPC over a Unix socket between app and CLI. The iOS companion uses the same protocol through a paired, default-off remote gateway (LAN or end-to-end encrypted relay).

See [Architecture](docs/architecture.md) for domains, layers, and dependency rules.

## Repository Structure

```
codans/
├── apps/mac/                   # Mac platform: Tuist project, sources, ghostty submodule
│   ├── codans/                 # The Mac app (App / Runtime / Process / Git / GitPlatform)
│   ├── codans-cli/             # `codans` CLI binary (RPC client to the running app)
│   ├── CodansKit/              # CLI-side library shared by codans-cli + tests
│   ├── CodansCore/          # Pure domain models (Project / Worktree / Tab / Pane / Tag)
│   ├── CodansIPC/           # JSON-RPC wire protocol shared by app + CLI + iOS app
│   ├── CodansRemote/        # Paired remote transport shared by Mac gateway and iOS app
│   ├── ThirdParty/ghostty/     # libghostty submodule (built into GhosttyKit.xcframework)
│   ├── Project.swift           # Tuist project definition
│   └── Makefile                # Mac-platform build targets
├── apps/ios/                   # iOS companion app (CodansMobile), separate Tuist project
├── apps/relay/                 # Go relay service, opaque encrypted transport
├── apps/website/               # Product website (Astro)
├── docs/                       # Current knowledge (product, architecture, domains, ADRs, runbooks)
├── skills/                     # Published Agent Skill content (text-only, no engineering coupling)
├── scripts/                    # Repo-wide scripts
├── mise.toml                   # Pinned tool versions (tuist / zig / swiftlint / xcbeautify)
├── Makefile                    # Top-level delegator → apps/mac/Makefile, apps/ios/Makefile
└── .github/workflows/          # CI workflows
```

## Golden Rules


1. **AGENTS.md is a map, not a manual** — keep this file under 150 lines
2. **Validate boundaries** — parse and validate data at system edges, never probe
3. **Prefer shared utilities** — centralize invariants, avoid hand-rolled duplicates
4. **Every complex change gets a plan** — write it in the ticket before building, not in `docs/`
5. **Fix the environment, not the prompt** — when agents struggle, add missing tools/docs/guardrails

## Documentation


| Directory | Purpose |
|---|---|
| [docs/README.md](docs/README.md) | Navigation: which page owns which topic, and the writing conventions |
| [docs/product.md](docs/product.md) | What the product is, for whom, and its boundaries |
| [docs/architecture.md](docs/architecture.md) | Module responsibilities, dependency direction, cross-module invariants |
| [docs/glossary.md](docs/glossary.md) | Domain terms. Use them in code, tickets, and docs |
| [docs/domains/](docs/domains/) | One page per area: model, rules, boundaries. Read the page before you change the area |
| [docs/adrs/](docs/adrs/) | Decision records: the reason behind a rule |
| [docs/runbooks/](docs/runbooks/) | Operations: crash reporting, the Homebrew release |
| [docs/lessons-learned/](docs/lessons-learned/) | Root-cause write-ups of hard bugs — pitfalls, fixes, recurrence checks |

Designs and execution plans live in tickets and pull requests, not in `docs/`. When a change alters behavior, update the domain page in the same pull request.

## Working with This Repository


- Before making changes, read the relevant docs for the area you're touching
- For complex work, write a plan in the ticket before starting
- Run lint and tests before submitting PRs
- Follow the dependency rules in architecture docs
- When something fails, ask: "What capability is missing?" — then add it

## Build & Test Commands

See [Quick Start](#quick-start). Top-level Makefile delegates platform targets to `apps/mac/Makefile` and `apps/ios/Makefile`. Run `make help` for the full list.

## Code Style & Conventions

- **Language:** Swift 6 with strict concurrency. Targets are wired via Tuist; do not edit the generated `.xcodeproj`/`.xcworkspace` directly.
- **Lint / format:** `swiftlint` (config `apps/mac/.swiftlint.yml`, `strict: true`) and `swift-format` (config `apps/mac/.swift-format.json`). Run `make mac-check` before committing.
- **Architecture:** hybrid TCA + `@Observable`. Domain types live in `CodansCore`; wire protocol in `CodansIPC`; app features under `apps/mac/codans/App/Features/<Feature>/`.
- **Module boundaries** (`Runtime`, `Process`, `Git`, `GitPlatform`, `App`) are enforced by folder convention + code review, not Tuist target edges. Do not add cross-module imports that bypass the documented boundary.
- **Subprocess:** always go through the shared `CommandRunner` in `apps/mac/codans/Process/`. Do not spawn `Process` directly inside feature modules.
- **Naming:** Swift API Design Guidelines. Filenames match the primary type. TCA reducers end with `Feature`, views with `View`.
- **Comments:** explain *why*, not *what*. Cite the ADR number or the domain page when a non-obvious decision is encoded in code.

## Agent skills

### Domain docs

Single-context. See `docs/agents/domain.md`.
