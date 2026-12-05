#!/bin/bash
# Start the tailer and an interactive Claude Code TUI in a detached 120x40 tmux
# session on a private tmux server. The environment is clean so that the TUI
# does not inherit variables of a parent agent session.
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=/tmp/codans-spike
PROJ=/tmp/codans-spike-proj
T=(tmux -L codans-spike)
nohup python3 "$DIR/tailer.py" "$OUT/hooks.jsonl" "$OUT/tail.jsonl" > "$OUT/tailer.log" 2>&1 &
echo $! > "$OUT/tailer.pid"
env -i HOME="$HOME" USER="$USER" SHELL=/bin/zsh TERM=xterm-256color LANG=en_US.UTF-8 PATH="$PATH" \
  "${T[@]}" new-session -d -s spike -x 120 -y 40 -c "$PROJ" /bin/zsh -f
"${T[@]}" pipe-pane -t spike "python3 $DIR/pane_logger.py $OUT/pane.jsonl"
"$DIR/act.sh" launch note
"${T[@]}" send-keys -t spike "claude --settings $OUT/settings.json --permission-mode default" Enter
