# iOS companion end-to-end harness

`harness.sh` checks the iOS companion against a real Mac gateway. It starts
an isolated Debug instance of Codans with Remote Access turned on. It then
issues pairing codes from that instance's Settings › Remote Access pane,
pressing the buttons through the accessibility API
(`.claude/skills/self-verify/ios-companion/ax.swift`). Finally it runs the `CodansMobile`
UI test (`apps/ios/CodansMobileUITests`) on a simulator.

| Case | What it proves |
|---|---|
| interactive | A "View and type" code opened as a `codans-pair:` link is confirmed, then pairs over Bonjour + TLS-PSK. The fixture project and its pane are listed. A line typed on the phone runs in the Mac pane, and the Mac reads the output back. |
| read-only | A "View only" pairing never shows the input bar. |
| composer | A "View and type" pairing opens the composer at the bottom of the home screen, picks Create New Worktree, and sends a message. The Mac creates the worktree on `agent/<first words of the message>` and starts the fake `claude` profile with the message as its prompt. The phone navigates to the new agent's pane. |
| size-follows | The pane's size follows the device in use. Typing on the phone lays the pane out for the phone's screen; typing on the Mac takes it back; closing the phone app hands it back. The PTY size is read through a zmx observer, which never types. |
| continuity | The phone keeps the same pane through a rotation, a trip to the background, and a relaunch that restores it from `@SceneStorage` with no tap. On an iPad or a Max iPhone the rotation flips the width class, and the sidebar must stay beside the terminal in landscape: the stand-in for folding an iPhone Duo until the Duo simulator (Xcode 27.1) is available. |
| revoke | Revoking every device in Settings removes their records and their Keychain keys. |

The UI test skips itself unless the harness passes a pairing code through a
`TEST_RUNNER_CODANS_E2E_*` variable, so `make ios-test` never needs a Mac.

## Run

```bash
make mac-build          # Debug Codans.app + CLI
make ios-generate
.claude/skills/self-verify/ios-companion/harness.sh \
  ~/Library/Developer/Xcode/DerivedData/codans-*/Build/Products/Debug/Codans.app
```

An optional second argument picks the simulator UDID; it must be on an
iOS 26 runtime. The default is the iPhone 17 Pro on iOS 26.

The terminal running the harness needs Accessibility permission. The
harness borrows the clipboard to copy the pairing code, then restores it.

### Through the relay

```bash
RELAY=1 CASES="interactive live-terminal live-input" .claude/skills/self-verify/ios-companion/harness.sh <Codans.app>
```

`RELAY=1` builds `apps/relay`, runs it on `127.0.0.1:3952` with a data dir
in the work files, allows the instance outside access and points it there
(`CODANS_RELAY_URL`), and launches the phone with `CODANS_FORCE_RELAY=1`
so it skips Bonjour. Every phone connection then runs simulator → relay →
Mac with TLS-PSK end to end, and the run checks that the relay paired
sessions. It needs Go. The relay secret the instance creates in the dev
channel's Keychain item is deleted afterwards, unless it existed before.

The Mac side alone, without a simulator:

```bash
make -C apps/relay run &      # 127.0.0.1:3050
TEST_RUNNER_CODANS_RELAY_TEST_URL=ws://127.0.0.1:3050 xcodebuild test -workspace apps/mac/codans.xcworkspace \
  -scheme Codans -destination 'platform=macOS' -only-testing:CodansTests/RelayEndToEndTests
```

## Driving the app by hand

`InteractiveDriverUITests/testDrive` is a command loop for exploring the
app from a shell instead of scripting a case. It reads one command per
`<n>.cmd` file in `CODANS_DRIVE_DIR` and writes the result to `<n>.out`:
launch, open a pairing link, tap by identifier, label or position, long
press, swipe, type, rotate, take a screenshot, dump the accessibility tree.
The commands are listed at the top of the test. It skips itself without
`CODANS_DRIVE_DIR`.

```bash
TEST_RUNNER_CODANS_DRIVE_DIR=/tmp/drive xcodebuild -workspace apps/ios/CodansMobile.xcworkspace \
  -scheme CodansMobile -skipPackagePluginValidation -destination 'platform=iOS Simulator,id=<UDID>' \
  test -only-testing:CodansMobileUITests/InteractiveDriverUITests/testDrive &
echo 'launch env=CODANS_FORCE_KEY_BAR=1' >/tmp/drive/1.cmd    # then 2.cmd, 3.cmd, …
```

## Isolation

- The instance gets a private config dir, zmx cache, socket and worktrees
  directory. It never touches the default dev or release instance. Its only
  agent profile runs a fake `claude` that prints its arguments, so no real
  agent session starts.
- The socket and the cache are short `/tmp` paths. zmx puts one socket per
  pane in the cache dir, and AF_UNIX paths are capped near 104 bytes. A long
  cache path makes every pane exit at spawn.
- zmx session daemons outlive the app on purpose, so quitting the instance
  leaves them running. On exit (and before a run reuses the cache dir) the
  harness and `tour.sh` kill every daemon whose socket is in their own cache
  dir (`.claude/skills/self-verify/ios-companion/zmx-cleanup.sh`) and warn if any survive.
  Deleting the cache dir without this leaves daemons nothing can reach.
- Pairing keys go into the login Keychain under
  `com.gumpw.codans.remote.codans-dev`, the same service the dev app uses.
  On exit the harness deletes the keys of every device it paired and no
  others.
- Before each case the simulator app is uninstalled and the simulator is
  rebooted. This clears the previous pairing. It also clears any leftover
  SpringBoard "Open in Codans?" prompt, which would otherwise answer the
  next link with a stale code.

## Known gap

When the Mac rejects a pairing (revoked or expired), the phone only sees a
handshake timeout. It shows "Your Mac did not answer in time" and keeps
retrying, instead of asking the user to pair again. The harness does not
cover this path.
