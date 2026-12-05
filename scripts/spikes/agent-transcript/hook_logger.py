#!/usr/bin/env python3
"""Append one JSON line for each Claude Code hook call. Print nothing, exit 0."""
import json
import os
import sys
import time

OUT = os.environ.get("SPIKE_HOOK_LOG", "/tmp/codans-spike/hooks.jsonl")

raw = sys.stdin.read()
try:
    payload = json.loads(raw)
except ValueError:
    payload = {"_raw": raw}
line = {
    "t": int(time.time() * 1000),
    "event": payload.get("hook_event_name") if isinstance(payload, dict) else None,
    "payload": payload,
}
with open(OUT, "a") as f:
    f.write(json.dumps(line) + "\n")
