#!/usr/bin/env bash
# Runs on the VM: points `current` at the new release and restarts the relay.
# When the new release does not answer its health probe, `current` goes back
# to the release it pointed at before and the script fails.
set -euo pipefail

: "${NEW_RELEASE:?NEW_RELEASE must name a directory under /opt/codans-relay/releases}"
# The root and the probe URL change only in tests.
root="${CODANS_RELAY_ROOT:-/opt/codans-relay}"
health_url="${CODANS_RELAY_HEALTH_URL:-http://127.0.0.1:3050/healthz}"
release_dir="${root}/releases/${NEW_RELEASE}"
[[ -x "${release_dir}/codans-relay" ]] || { echo "missing ${release_dir}/codans-relay" >&2; exit 1; }

mkdir -p "${root}/shared/data"
chmod 700 "${root}/shared/data"

previous_dir="$(readlink "${root}/current" 2>/dev/null || true)"

healthy() {
  local _
  for _ in $(seq 1 20); do
    curl --fail --silent --max-time 2 "${health_url}" >/dev/null 2>&1 && return 0
    sleep 0.5
  done
  return 1
}

activate() {
  install -m 0644 "$1/codans-relay.service" /etc/systemd/system/codans-relay.service
  systemctl daemon-reload
  systemctl enable codans-relay >/dev/null
  ln -sfn "$1" "${root}/current"
  systemctl restart codans-relay
}

activate "${release_dir}"
if ! healthy; then
  echo "release ${NEW_RELEASE} did not answer ${health_url}" >&2
  systemctl --no-pager --lines=30 status codans-relay >&2 || true
  if [[ -n "${previous_dir}" && "${previous_dir}" != "${release_dir}" && -x "${previous_dir}/codans-relay" ]]; then
    echo "going back to ${previous_dir}" >&2
    activate "${previous_dir}"
    healthy || echo "the previous release does not answer either" >&2
  fi
  exit 1
fi
systemctl --no-pager --lines=0 status codans-relay
