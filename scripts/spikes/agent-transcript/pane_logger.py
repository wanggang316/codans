#!/usr/bin/env python3
"""Target of `tmux pipe-pane`: log each chunk of terminal output with its arrival time."""
import base64
import json
import os
import sys
import time

OUT = sys.argv[1] if len(sys.argv) > 1 else "/tmp/codans-spike/pane.jsonl"
fd = sys.stdin.fileno()
with open(OUT, "a") as f:
    while True:
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        f.write(json.dumps({"t": int(time.time() * 1000), "n": len(chunk),
                            "b64": base64.b64encode(chunk).decode()}) + "\n")
        f.flush()
