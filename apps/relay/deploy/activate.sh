#!/usr/bin/env bash
# Runs on the VM: points `current` at the new release, restarts the relay and
# checks that it answers. A release that does not come up healthy is rolled
# back to the one it replaced, and the script exits non-zero.
set -euo pipefail

: "${NEW_RELEASE:?NEW_RELEASE must name a directory under /opt/codans-relay/releases}"
root=/opt/codans-relay
release_dir="${root}/releases/${NEW_RELEASE}"
health_url=http://127.0.0.1:3050/healthz
keep_releases=5
[[ -x "${release_dir}/codans-relay" ]] || { echo "missing ${release_dir}/codans-relay" >&2; exit 1; }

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

# The service counts as up once it has answered /healthz; a binary that
# crashes on start is restarted by systemd every 2 s and never does.
healthy() {
  local attempt
  for attempt in $(seq 1 15); do
    if systemctl is-active --quiet codans-relay && curl -fsS -m 2 -o /dev/null "${health_url}"; then
      return 0
    fi
    sleep 1
  done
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
