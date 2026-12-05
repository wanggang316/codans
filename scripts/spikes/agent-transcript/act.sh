#!/bin/bash
# Run one tmux action against the spike session and log its wall-clock time.
# Usage: act.sh <label> paste <text> | type <text> | key <tmux key>... | note
set -euo pipefail
LOG=${SPIKE_ACTION_LOG:-/tmp/codans-spike/actions.jsonl}
TMUX_CMD=(tmux -L codans-spike)
TARGET=spike
label=$1; kind=$2; shift 2
now() { python3 -c 'import time;print(int(time.time()*1000))'; }
log() { printf '{"t": %s, "label": "%s", "action": "%s"}\n' "$(now)" "$label" "$1" >> "$LOG"; }
case "$kind" in
  paste)
    printf '%s' "$1" | "${TMUX_CMD[@]}" load-buffer -b spike -
    log paste
    "${TMUX_CMD[@]}" paste-buffer -p -b spike -t "$TARGET"
    sleep 0.15
    log enter
    "${TMUX_CMD[@]}" send-keys -t "$TARGET" Enter
    ;;
  type)
    log type-start
    text=$1
    for ((i = 0; i < ${#text}; i++)); do
      "${TMUX_CMD[@]}" send-keys -t "$TARGET" -l "${text:$i:1}"
      sleep 0.03
    done
    log type-end
    sleep 0.15
    log enter
    "${TMUX_CMD[@]}" send-keys -t "$TARGET" Enter
    ;;
  key)
    log "key:$*"
    "${TMUX_CMD[@]}" send-keys -t "$TARGET" "$@"
    ;;
  note)
    log note
    ;;
esac
