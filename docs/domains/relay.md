# Relay

The Relay makes a paired Mac reachable from outside its LAN without exposing
the Mac's gateway port. It is an opaque transport service, not an Agent
host, a session-history service, or an application data cache. The Mac and
phone terminate the inner mutually authenticated TLS-PSK connection. See
[Remote access and iOS companion](ios-companion.md) for device permissions,
pairing, routes and client state.

## Model and ownership

- A Mac holds a per-channel random secret in its Keychain. The client derives
  a Mac ID from the first 16 bytes of SHA-256 of
  `codans-relay-mac-id-v1` concatenated with the secret, base64url-encoded.
  The Relay registers the Mac ID and hash of the bearer at first use. The
  current server checks ID syntax and stored secret equality, not the
  client-side derivation itself. It does not establish a human account.
- Each phone derives its Relay token from the already paired PSK using
  HMAC-SHA256 with `codans-relay-token-v1`. The Mac publishes token hashes
  to the Relay and republishes them on a control reconnect or device change.
  A valid Relay token only admits the connection; the end-to-end TLS peer
  proof and Mac permission decide what that device may do. A bearer token
  is not a substitute for the PSK.
- The server stores metadata only: Mac registrations (ID, secret hash,
  token hashes, whether the list has been set, last declared state and
  last-seen time) in the configured data directory's `relay.json`.
  Control WebSockets and pending session routing are in memory. The Relay
  does not persist terminal output, files, conversation bodies or a
  replay log. The outer HTTP/reverse-proxy logs may include routing metadata
  and IPs; do not interpret encryption as no retained metadata.
- `Store` is the sole writer of registrations. It serializes JSON,
  writes a temporary file, fsyncs and renames it under its mutex. A token
  update changes in-memory admission even if persistence fails; a
  restart's state then depends on the last successfully persisted file.
  A Relay restart reopens that file including the last token list, but does
  not resume an in-memory WebSocket. A control reconnect republish does
  not have a separate token-snapshot generation or acknowledgement. The
  endpoints reconnect, and the inner Mac-side authentication remains required.

## Relay protocol (v1)

The phone and Mac make outbound WebSocket connections. Production uses
`wss://relay.codans.dev` through Caddy; the relay executable serves HTTP/ws
on loopback. Both endpoints connect their end-to-end TLS engine through a
local TCP bridge (Network.framework requires a stream endpoint), so the
intermediary sees ciphertext rather than RPC frames. If multiplexing is
negotiated inside TLS, the Relay remains unaware of the logical channels.

| Endpoint | Caller | Purpose |
|---|---|---|
| `GET /v1/mac/{macID}/control` | Mac | Register/check secret, publish admission/state, receive incoming session notices. A new control replaces the old. |
| `GET /v1/mac/{macID}/session/{sessionID}` | Mac | Open the matching pending session half. |
| `GET /v1/connect/{macID}` | Phone | Check phone bearer, availability and limits, reserve a session and await the Mac half. |
| `GET /healthz` | Public | HTTP liveness, not a real paired round-trip or capacity check. |

Credentials use `Authorization: Bearer`. Before upgrading the phone checks
token and reachability; server rate/slot limits apply. The control message
`incoming` names the pending session. Matching Mac half claims it once;
the server forwards complete WebSocket messages bidirectionally and closes
both when either forwarding direction fails. If the Mac cannot accept the
session it can send `reject` with its session ID. Control messages are typed
JSON: `tokens`, `state` (online/sleeping/disabled), `reject`.

Refusal reasons are carried as `X-Codans-Reason`: device_not_allowed or
tokens_pending (403), mac_offline/mac_sleeping/relay_disabled (404),
rate_limited/session_limit (429). Where known, 404 includes
`X-Codans-Last-Seen` in Unix seconds. Application close codes:
4000 control replaced, 4502 Mac unreachable, 4503 Mac refused, 4504 timeout
waiting for the Mac. Malformed IDs are 400; missing or malformed Authorization is 401; a
nonmatching bearer is 403. Registration exhaustion is 503. Unknown optional messages/headers do not change older
client behavior.

## Limits and lifecycle

- Default admission: 32 simultaneous sessions per Mac; 60 connect attempts
  per minute per Mac and IP; 10 registrations per IP per hour; 10,000 total
  registrations; up to 1,024 token hashes in a publication. The message read
  limit is 1MiB. The 10,000-record cap is not a demonstrated capacity.
- The normal wait budget for a Mac half is five seconds. Once claimed, the
  waiting path relies on the matching Mac handler delivering its result.
  Do not infer a hard deadline covering every possible upgrade/cleanup
  state from this setting alone.
- WebSocket ping interval is 25 seconds; client idle timeout is 75 seconds
  and opening a Mac control has a separate 15-second deadline.
  `RelayConnector` applies jittered backoff, replaces the control on network
  change or wake, and resets the backoff after a stable control drops (a jittered delay of about one second).
  State declarations sleeping/disabled allow specific refusal messages.
  Existing pipes and control replacement have distinct lifetimes.
- The service is one Go process backed by a local registration file. The
  routing map is process-local. Random load balancing of separate control
  and session-half requests is not supported by this architecture.
  No server-side content history, account system, global user quota,
  multi-region routing, delivery replay or offline Agent control is implied.

## Operations

Implementation and isolated tests: `apps/relay/internal/relay/` and
`cmd/codans-relay/` under the relay module. `make test` in that module
runs go vet and race-enabled tests. The Swift endpoints are
`apps/mac/CodansRemote/RemoteRelay.swift`, `RelayPipe.swift`,
Mac `RelayConnector` and the mobile bridge/connection feature. The existing
[relay README](../../apps/relay/README.md) describes running and deploying
the service. Deployment uses systemd, Caddy and the existing activation
pipeline; changes under `apps/relay/` pushed to main trigger automatic
deployment. Do not run that deploy pipeline merely to test a documentation
change. The liveness probe only checks that the HTTP handler answers.

The [original iOS design record](../design-docs/ios-companion.md#relay-protocol-v1)
is retained as a historical compatibility link for older source references;
this domain page is the current Relay contract.
