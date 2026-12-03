#!/usr/bin/env bash
# Runs on the VM as /opt/codans-relay/bin/activate.sh (each deploy installs
# the new release's copy there first): points `current` at the new release,
# restarts the relay and runs every probe in the release's deploy/healthcheck.
# A release whose probes do not pass is rolled back to the one it replaced,
# and the script exits non-zero. Follows the nanops-vm conventions: releases
# under releases/<name>, an atomic `current` switch, one named unit, and no
# deploy without passing probes.
set -euo pipefail

: "${NEW_RELEASE:?NEW_RELEASE must name a directory under /opt/codans-relay/releases}"
root=/opt/codans-relay
release_dir="${root}/releases/${NEW_RELEASE}"
keep_releases=5
[[ -x "${release_dir}/codans-relay" ]] || { echo "missing ${release_dir}/codans-relay" >&2; exit 1; }
[[ -s "${release_dir}/deploy/healthcheck" ]] || { echo "missing ${release_dir}/deploy/healthcheck" >&2; exit 1; }

mkdir -p "${root}/shared/data"
chmod 700 "${root}/shared/data"

# Empty on the first deploy, when there is nothing to roll back to.
previous_dir="$(readlink "${root}/current" 2>/dev/null || true)"

activate() {
  install -m 0644 "$1/codans-relay.service" /etc/systemd/system/codans-relay.service
  systemctl daemon-reload
  systemctl enable codans-relay >/dev/null
  ln -sfn "$1" "${root}/current"
  systemctl restart codans-relay
}

# Runs the probes nanops-monitor will run for the release in `current`:
# "<name> <url> [<expected-status>]" per line, 200 by default, redirects not
# followed. Prints the ones that fail.
probes_pass() {
  local name url want got failed=0
  while read -r name url want _; do
    [[ -n "${name}" && "${name}" != \#* ]] || continue
    got="$(curl -sS -m 10 -o /dev/null -w '%{http_code}' "${url}" 2>/dev/null || true)"
    if [[ "${got}" != "${want:-200}" ]]; then
      echo "    probe ${name}: ${url} answered ${got:-nothing}, want ${want:-200}" >&2
      failed=1
    fi
  done < "${root}/current/deploy/healthcheck"
  return "${failed}"
}

# The release counts as up once the unit is active and every probe passes; a
# binary that crashes on start is restarted by systemd every 2 s and never is.
healthy() {
  local attempt
  for attempt in $(seq 1 8); do
    if systemctl is-active --quiet codans-relay && probes_pass 2>/dev/null; then
      return 0
    fi
    sleep 2
  done
  probes_pass || true # once more, to show what fails
  return 1
}

activate "${release_dir}"
if healthy; then
  echo "==> ${NEW_RELEASE} is healthy"
else
  echo "==> ${NEW_RELEASE} did not become healthy" >&2
  journalctl -u codans-relay -n 30 --no-pager >&2 || true
  if [[ -n "${previous_dir}" && "${previous_dir}" != "${release_dir}" && -x "${previous_dir}/codans-relay" ]]; then
    echo "==> rolling back to ${previous_dir##*/}" >&2
    activate "${previous_dir}"
    healthy && echo "==> rolled back; ${previous_dir##*/} is healthy" >&2 \
      || echo "==> the rollback is not healthy either: the relay is DOWN" >&2
  else
    echo "==> no previous release to roll back to: the relay is DOWN" >&2
  fi
  exit 1
fi
systemctl --no-pager --lines=0 status codans-relay

# Keep the newest releases plus the one just replaced, so a manual rollback
# stays possible and automatic deploys do not fill the disk.
cd "${root}/releases"
ls -1t | tail -n "+$((keep_releases + 1))" | while IFS= read -r old; do
  [[ -n "${old}" && "${old}" != "${NEW_RELEASE}" && "${root}/releases/${old}" != "${previous_dir}" ]] || continue
  echo "==> removing old release ${old}"
  rm -rf -- "${root}/releases/${old:?}"
done
