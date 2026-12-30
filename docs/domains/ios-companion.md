# Remote access and iOS companion

Codans Mobile is a remote view of the running Mac app. It does not execute
shells, git, or Agent CLIs on iOS. The Mac owns each Pane, terminal session
and catalog and mediates agents running on the Mac or its configured SSH Host. The phone observes and
controls the Mac through the same JSON-RPC methods as the CLI, subject to
explicit device permissions. The [Relay](relay.md) extends this connection
outside the local network.

## Scope and ownership

This page owns pairing, the Mac's Remote Access gateway, device authorization,
the mobile connection and cache, and the live terminal and input contract.
[Terminal runtime](terminal-runtime.md) owns the zmx daemon and local surface.
[CLI](cli.md) owns the shared IPC contract; [Settings](settings.md) owns settings
persistence. [iOS TestFlight](../runbooks/ios-testflight.md) owns release setup.

## Model

- A Mac has a remote gateway scoped to its build channel.
- A paired device has a stable device ID, name, permission, pending/active
  state, creation and last-seen time, and a random per-device key. The Mac is
  the authority for this binding. The pairing payload also identifies the
  channel and gateway service and may include Relay coordinates.
- A phone can remember several paired Macs; its active gateway selects which
  workspace it shows. Project, Worktree, Tab and Pane IDs refer to the Mac's
  catalog, not copies that the phone can mutate locally.
- The transport session is either LAN or relayed. A compatible peer carries
  its logical control, event and terminal channels inside one authenticated
  multiplexed connection. Separate connections are the compatibility
  fallback. Routing does not create a second execution session.

## Pairing and lifecycle

**Available:** enable Settings → Remote Access on the Mac; choose Pair New
Device, then scan or paste the versioned `codans-pair:` payload on the phone.
A link opened by an external app requires confirmation. The phone's no-device
state explains where to get the pairing code. The Mac creates a pending
device with a random 32-byte key and read-only permission by default; the user
can opt into interactive permission. A pending pairing expires after 10
minutes if unused. The first successful authenticated connection activates
the device. The pairing code is a credential and must not be logged or shared.

The gateway, outside access and idle-sleep prevention are all default off.
Disabling Remote Access withdraws Bonjour, closes the listener and remote
connections, and stops the connector. `CODANS_REMOTE_DISABLED=1` forces it
off in isolated instances even if settings enable it. The keep-awake option
holds an idle-sleep assertion only while the gateway is on and at least one valid device credential exists
(including a pending pairing); it neither wakes a sleeping Mac nor prevents deliberate sleep. Outside
access is a separate opt-in. See [Environment](environment.md#remote-access-overrides).

Bonjour advertises `_codans._tcp` with the build channel and protocol major.
The phone filters registrations by build channel and service name, races viable endpoints
(`CandidateRace`), and authenticates the winner and checks the protocol during the handshake; a Bonjour record alone is
not proof that the Mac is awake or that its key is accepted. Debug and Release
remain distinct. Device credentials are stored in non-synchronizable Keychain
items (on iOS, ThisDeviceOnly), not in pairing metadata or logs.
`PairedDeviceStore` is the sole writer of Mac `remote-devices.json`. It keeps
device metadata under the state root and keys in the Keychain. Forget on a
phone removes its local association; revoke on the Mac removes permission
and its persistent key and closes the device's connections. When the last connected device is revoked, the gateway can retain a
refusing-only listener with a new unheld random credential for 90 seconds
so the old peer receives an explicit refusal instead of a missing Mac.

## Authorization

- Transport: mutually authenticated TLS-PSK using TLS 1.2 ECDHE-PSK with
  ChaCha20-Poly1305. Each device has its own securely generated key. The TLS
  listener registers the admitted keys and is rebuilt when the set changes.
- Peer identity: before RPC, `RemotePeerProof` proves possession of the named
  device's key using HMAC over the TLS exporter of this session. The Mac cannot
  trust a claimed device identity merely because TLS succeeded: any paired key
  could have completed the handshake. Proof is tied to this connection.
- Admission: the gateway bounds unauthenticated connections (8 concurrent),
  with a 10-second proof/handshake timeout. Revocation and permission changes
  are applied by the Mac, not by the Relay.
- Method tiers live in the exhaustive `IPC.Method.remoteTier` table. Read-only
  permits observations (hierarchy, Agent state, terminal reads and streams).
  Interactive extends it with permitted launches, terminal input and specific
  hierarchy actions. Local-only methods remain forbidden remotely. Do not
  grant remote privileges merely because a local CLI method exists.
- Every remote request resolves the current device permission in
  `PairedDeviceStore`, and the router rejects unauthorized requests before a
  handler runs. Closing affected connections causes a new handshake to refresh
  the client's permission. Remote callers have no local peer PID; they cannot
  use local process ancestry to claim a Pane.
- Interactive access can execute shell commands as the Mac user. Closing a
  Pane or Tab ends the process and requires confirmation. Archive uses the
  shared Mac lifecycle and is available for a linked worktree; removal and
  arbitrary raw/broadcast input remain local-only. Read-only remains the
  default.

## Connection and synchronization

`ConnectionFeature` owns the phase machine: idle → discovery → handshake →
sync → live, or reconnecting / offline / failed. A successful socket alone
is not live: the authenticated initial `events.subscribe` snapshot must arrive.

LAN is preferred. If the pairing knows a relay, Bonjour has a short budget
(one second in the current implementation); a cellular-only path skips
Bonjour. LAN discovery or timeout failures may fall back to the Relay, but
a real authentication or protocol rejection by the Mac must not be bypassed.
The phone learns its Relay coordinates from a sufficiently new authenticated
Mac on LAN, without re-pairing; an older Mac cannot erase the information it
does not understand. While live through the relay, it probes LAN every 60
seconds and reconnects only if an authenticated LAN endpoint answers. Network
changes re-evaluate routes; a working LAN connection can first be checked by
ping rather than unnecessarily replaced.

The connection opens control and events side by side on a Mac known to mux
(`MuxMemory`); otherwise it negotiates capability, falling back to separate
connections when needed. Multiplexing frames contain type, channel ID and
length, with max payload 16KiB, initial per-channel receive window 256KiB,
64KiB credit threshold, at most eight logical channels. Control and events
are isolated from terminal congestion through channel flow control. The
compatibility path keeps streams separate because a streaming method serves
frames serially. Closing or revoking a connection closes its channels.
Protocol major mismatch is an incompatibility, and optional fields/features
degrade by negotiated minor/capability. Current Mac `system.hello` reports
protocol minor 4.

The event stream sends a full snapshot followed by hierarchy replacements,
per-Pane Agent state upserts/removals, and heartbeats (30s). Sequence numbers
order the frames; they are not a durable resume token. EventHub coalesces
changes over a bounded window and keeps at most one pending value per topic
per slow subscriber. Pane text is not included. Reconnect requests a new
snapshot rather than replaying old writes. The client keeps a versioned
per-gateway workspace cache in Application Support, updated only while live;
show stale cached contents with their last sync time until replaced by a
fresh snapshot. The default app does not promise unseen history while a Mac
is offline.

The phone's backoff starts at 0.5s and grows to a 30s cap with jitter. Incoming
heartbeats refresh contact; 60s silence triggers reconnect. The whole attempt
has a deadline. Control timeouts are checked by a short ping; idempotent
reads may retry once, but writes and raw keystrokes are not retried. The app
holds connections for a short, OS-bounded background grace then closes them.
A returned foreground starts a fresh attempt. The in-app status, recovery
action and connection details are derived from `ConnectionHealth`.
Distinguish offline, missing key, local network denial, incompatible peer,
TLS rejection and Relay refusal. An HTTP 403 from Relay does not establish
that the Mac revoked the device; do not count it as a TLS refusal.

## Live terminal and input

- `pane.attachStream` streams terminal frames with `seq` and an `epoch`:
  reset (snapshot), output, resized, heartbeat, exited. The zmx observer
  protocol uses `Observe` / `ObserveState` / `ObserveResize`; observer input
  and resize do not become PTY leader. An old daemon can fall back to an
  approximate `History vt` snapshot.
- `ZmxStreamDecoder` discards pre-state output already included in the initial
  state, and `PaneStreamSession` coalesces output, caps its backlog at 1MiB and
  forces a new epoch/reset on overflow. The host drains the daemon
  continuously rather than blocking it on a slow phone. A closed/revoked
  connection must free the stream; four streams per caller, sixteen total.
- The SwiftTerm mirror is render-only, uses the actual PTY grid and theme, and
  must not answer terminal queries from its own emulator. A phone can take
  the PTY size through a separate terminal seat (zmx Claim/Release); viewing
  does not steal a visible Mac's layout. Typing, explicit Take Over/Fit, and
  background release follow the existing leader arbitration. On old daemons
  or panes without seats, the mirror and Mac surface input remain the
  fallback; an exited pane is not silently restarted.
- Input goes through ordered `terminal.sendEvents` (key, text, paste, delay)
  or the seat's input path if it owns the size. Committed IME text is distinct
  from paste; bound app shortcuts are blocked by the remote key guard.
  Per-call limits include 256 events and 2 seconds total delay; individual
  events can be rejected with a reason. An unsupported/non-live surface
  gives a visible recovery action. Input is disabled while disconnected:
  replaying a stale key into a different shell state is unsafe.
- The compose card retains a failed draft; retrying an Agent launch reuses a
  worktree already created by that attempt. An authenticated launch does not
  take keyboard focus from the Mac. File attachment inserts a bounded
  worktree-relative path; a Project on another host has no attachment picker.
- Full-screen TUI scrolling differs from local history scrolling. The client
  coalesces wheel counts, pipelines up to four outstanding reports, asks for
  16ms stream output coalescing, and renders intermediate finger travel
  bounded to two rows, removing confirmed program movement from that offset.
  Scroll diagnostics report request-to-response and draw timings; the
  renderer does not move against the finger or scroll past the end.

## Experience and boundaries

The mobile Home lists Projects and Worktrees with Agent status, Pull Request,
diff, pinned/unread badges and search, with a composer to launch an Agent and
a separate Agents list. Worktree detail opens the remembered Pane or active
Pane and exposes a pane navigator. Regular width can show the Mac Tab's split
layout (four live streams, placeholders for the rest); each scene remembers
its own selection. The device can interact according to permission; the
Mac continues execution. There is no account/password signup for the Relay,
and no phone-side Agent runtime. The shipping route is a real terminal;
do not rely on unmerged structured transcript features as current behavior.

## Implementation and verification

Shared protocol and transport are under `apps/mac/CodansIPC/` and
`apps/mac/CodansRemote/`. Gateway, pairing and connector live in
`App/Features/RemoteGateway/`; event and terminal streams in
`App/Features/Socket/`. Client state, cache, composer and terminal are in
`apps/ios/CodansMobile/`. Unit tests cover TLS proof, remote tiers, router,
stream reset and overflow, and mobile connection/recovery features.
`make ios-build` builds the simulator app (iOS 26+). The
[iOS self-verify harness](../../.claude/skills/self-verify/ios-companion/README.md)
requires its isolated Debug fixture; do not run it against a user's live
catalog, socket, Keychain or daemon. Physical-device network, permission and
input behavior require real acceptance, not just simulator compilation.
