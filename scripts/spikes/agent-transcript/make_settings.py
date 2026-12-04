#!/usr/bin/env python3
"""Write a settings file that registers hook_logger.py for the events of the spike."""
import json
import os
import sys

out = sys.argv[1] if len(sys.argv) > 1 else "/tmp/codans-spike/settings.json"
logger = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hook_logger.py")
cmd = {"type": "command", "command": f"python3 {logger}"}
with_matcher = ["PreToolUse", "PostToolUse", "PermissionRequest"]
without_matcher = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "SessionEnd"]
hooks = {e: [{"matcher": "*", "hooks": [cmd]}] for e in with_matcher}
hooks.update({e: [{"hooks": [cmd]}] for e in without_matcher})
with open(out, "w") as f:
    # The user's settings can allow Bash commands; an "ask" rule keeps the prompt.
    json.dump({"permissions": {"ask": ["Bash"]}, "hooks": hooks}, f, indent=2)
