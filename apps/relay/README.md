# codans-relay

The relay that lets the codans iOS companion reach a Mac from outside its
network. It is a dumb pipe: it pairs a phone's WebSocket with the Mac's
WebSocket and forwards binary messages verbatim. The phone's TLS-PSK session
runs end to end inside that byte stream, so the relay only ever sees
ciphertext and routing IDs, and it stores only SHA-256 hashes of the Mac
secret and of phone tokens.

The protocol (v1: endpoints, credentials, limits, keepalive) is specified in
[docs/design-docs/ios-companion.md](../../docs/design-docs/ios-companion.md#relay-protocol-v1),
decisions D55–D60.

Relay-specific close codes: `4000` control connection replaced by a newer one,
`4502` the Mac could not be notified or its session upgrade failed, `4503` the
Mac rejected the session (the close reason says why), `4504` the Mac did not
open its half of the session within 5 s.

A refused `connect` says why in the `X-Codans-Reason` response header
(`mac_offline`, `mac_sleeping`, `relay_disabled`, `device_not_allowed`,
`tokens_pending`, `rate_limited`, `session_limit`), and a `404` carries
`X-Codans-Last-Seen` (Unix seconds) when the Mac has been connected before.

## Run

```bash
go run ./cmd/codans-relay -listen 127.0.0.1:3050 -data ./data
curl http://127.0.0.1:3050/healthz   # ok
```

Flags fall back to `CODANS_RELAY_LISTEN` and `CODANS_RELAY_DATA`. The relay
speaks plain HTTP/ws; in production Caddy terminates TLS in front of it.
State (registrations and token-hash lists) lives in `<data>/relay.json`.

## Test

```bash
make test          # go vet + go test -race ./...
```

## Deploy

Runs on the nanops VM under systemd, behind Caddy (`relay.codans.dev`; the
Cloudflare record is DNS only, so Caddy's Let's Encrypt certificate is what
clients see).

```bash
make deploy        # build linux/amd64, upload to /opt/codans-relay/releases/<sha-ts>/, activate
```

Merging a change under `apps/relay/` to `main` deploys it: the `relay`
workflow runs the tests, then the same `make deploy` with a key from the
`RELAY_DEPLOY_SSH_KEY` secret, pinned to the host key in
`RELAY_DEPLOY_KNOWN_HOSTS`, and finally checks the public `/healthz`. Both
secrets live in the `relay` environment, whose deployment branches are
limited to `main`. It can
also be started by hand from the Actions tab.

`deploy/activate.sh` installs the systemd unit, points
`/opt/codans-relay/current` at the new release, restarts the service and
waits for `/healthz`. A release that does not come up within 15 s is rolled
back to the one it replaced and the deploy fails. The five newest releases
are kept on the VM. A restart drops connected Macs and phones for a moment;
they reconnect by themselves.
The Caddy snippet is installed once by hand:

```bash
scp deploy/codans-relay.caddy root@<vm>:/etc/caddy/conf.d/codans-relay.caddy
# `caddy validate` runs as root and creates the log file root-owned; hand it
# to caddy before reloading, or the reload fails with "permission denied".
ssh root@<vm> 'touch /var/log/caddy/codans-relay.log && chown caddy:caddy /var/log/caddy/codans-relay.log \
  && caddy validate --config /etc/caddy/Caddyfile && systemctl reload caddy'
```
