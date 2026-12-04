#!/usr/bin/env bash
# Atomically swap to a new release tarball, the way the other projects on the
# nanops VM do (inboxlm, cotask), then gate it on its probes.
#
# Invoked over SSH by `make deploy`, from a laptop or from the relay workflow.
# Lives on the VM at /opt/codans-relay/bin/activate.sh: `make deploy` installs
# it there when it is missing, and it updates itself from every activated
# release, so a changed activate.sh takes effect on the deploy after its own.
#
# Args:
#   $1  absolute path to the release tarball on this host
#   $2  release name (e.g. 20261203-011500-abc1234), the directory name
#
# A release whose probes do not pass is rolled back to the one it replaced,
# and the script exits non-zero.

set -euo pipefail

TARBALL="${1:?tarball path required}"
RELEASE_NAME="${2:?release name required}"

ROOT=/opt/codans-relay
RELEASES_DIR="$ROOT/releases"
SHARED_DIR="$ROOT/shared"
RELEASE_DIR="$RELEASES_DIR/$RELEASE_NAME"
KEEP_RELEASES=5
UNIT=codans-relay.service

log() { printf '\033[36m[activate]\033[0m %s\n' "$*"; }
err() { printf '\033[31m[activate]\033[0m %s\n' "$*" >&2; }

# ---------------------------------------------------------------
# Sanity. The relay has no environment variables, so there is no
# project-env-install step and no shared/.env.
# ---------------------------------------------------------------
[[ -f "$TARBALL" ]] || { err "Tarball not found: $TARBALL"; exit 1; }
[[ "$RELEASE_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { err "Bad release name: $RELEASE_NAME"; exit 1; }
mkdir -p "$RELEASES_DIR" "$ROOT/bin" "$SHARED_DIR/data"
chmod 700 "$SHARED_DIR/data"

# ---------------------------------------------------------------
# Extract release
# ---------------------------------------------------------------
log "Extracting $TARBALL to $RELEASE_DIR"
mkdir -p "$RELEASE_DIR"
tar -xzf "$TARBALL" -C "$RELEASE_DIR"

[[ -x "$RELEASE_DIR/codans-relay"       ]] || { err "relay binary missing in release";      exit 1; }
[[ -s "$RELEASE_DIR/deploy/healthcheck" ]] || { err "deploy/healthcheck missing in release"; exit 1; }

# Empty on the first deploy, when there is nothing to roll back to.
PREVIOUS_DIR="$(readlink "$ROOT/current" 2>/dev/null || true)"

# ---------------------------------------------------------------
# Sync the unit shipped in a release, switch `current` to it, restart.
# Releases made before this script kept the unit at their top level.
# ---------------------------------------------------------------
activate() {
  local dir="$1" src dst="/etc/systemd/system/$UNIT"
  src="$dir/deploy/$UNIT"
  [[ -f "$src" ]] || src="$dir/$UNIT"
  if [[ -f "$src" ]] && ! cmp -s "$src" "$dst" 2>/dev/null; then
    log "Updating systemd unit: $UNIT"
    install -m 644 "$src" "$dst"
    systemctl daemon-reload
  fi
  systemctl enable "$UNIT" >/dev/null
  log "Switching $ROOT/current -> ${dir##*/}"
  ln -sfn "$dir" "$ROOT/current"
  log "Restarting $UNIT"
  systemctl restart "$UNIT"
}

# ---------------------------------------------------------------
# Health check: the probes nanops-monitor runs for the release in `current`,
# "<name> <url> [<expected-status>]" per line, 200 by default, redirects not
# followed. A release without the file (an old one, on rollback) is checked
# on the relay's own endpoint.
# ---------------------------------------------------------------
probes_pass() {
  local file="$ROOT/current/deploy/healthcheck" name url want got failed=0
  if [[ ! -f "$file" ]]; then
    curl -fsS --max-time 3 -o /dev/null http://127.0.0.1:3050/healthz
    return
  fi
  while read -r name url want _; do
    [[ -n "$name" && "$name" != \#* ]] || continue
    got="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)"
    if [[ "$got" != "${want:-200}" ]]; then
      err "probe $name: $url answered ${got:-nothing}, want ${want:-200}"
      failed=1
    fi
  done < "$file"
  return "$failed"
}

# Up once the unit is active and every probe passes; a binary that crashes on
# start is restarted by systemd every 2 s and never is.
healthy() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    if systemctl is-active --quiet "$UNIT" && probes_pass 2>/dev/null; then
      log "Health OK after $i attempt(s)"
      return 0
    fi
    sleep 2
  done
  probes_pass || true # once more, to show what fails
  return 1
}

activate "$RELEASE_DIR"
if ! healthy; then
  err "$RELEASE_NAME did not become healthy"
  systemctl --no-pager --lines=20 status "$UNIT" >&2 || true
  if [[ -n "$PREVIOUS_DIR" && "$PREVIOUS_DIR" != "$RELEASE_DIR" && -x "$PREVIOUS_DIR/codans-relay" ]]; then
    err "Rolling back to ${PREVIOUS_DIR##*/}"
    activate "$PREVIOUS_DIR"
    if healthy; then
      err "Rolled back; ${PREVIOUS_DIR##*/} is healthy"
    else
      err "The rollback is not healthy either: the relay is DOWN"
    fi
  else
    err "No previous release to roll back to: the relay is DOWN"
  fi
  rm -f "$TARBALL"
  exit 1
fi

# ---------------------------------------------------------------
# Cleanup: keep the newest releases, and always the one just replaced.
# ---------------------------------------------------------------
log "Pruning old releases (keeping $KEEP_RELEASES newest)"
cd "$RELEASES_DIR"
# shellcheck disable=SC2012
ls -1t | tail -n "+$((KEEP_RELEASES + 1))" | while IFS= read -r old; do
  [[ -n "$old" && "$old" != "$RELEASE_NAME" && "$RELEASES_DIR/$old" != "$PREVIOUS_DIR" ]] || continue
  rm -rf -- "${RELEASES_DIR:?}/$old"
done

rm -f "$TARBALL"

# Self-update from the activated release so a fixed activate.sh ships with the
# next deploy. Runs last so we never overwrite the script we're executing.
SELF_SRC="$RELEASE_DIR/deploy/activate.sh"
SELF_DST="$ROOT/bin/activate.sh"
if [[ -f "$SELF_SRC" ]] && ! cmp -s "$SELF_SRC" "$SELF_DST" 2>/dev/null; then
  log "Updating $SELF_DST from release"
  install -m 755 "$SELF_SRC" "$SELF_DST"
fi

log "Activated $RELEASE_NAME"
log "SHA: $(cat "$RELEASE_DIR/SHA" 2>/dev/null || echo unknown)"
log "Built: $(cat "$RELEASE_DIR/BUILT_AT" 2>/dev/null || echo unknown)"
