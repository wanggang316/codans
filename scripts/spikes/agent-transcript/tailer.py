#!/usr/bin/env python3
"""Tail the transcript of each session that the SessionStart hook reports.

Reads transcript_path from hooks.jsonl, polls each file every 20 ms and logs
the structure of each new line. It does not log message text.
"""
import json
import os
import sys
import time

HOOKS = sys.argv[1] if len(sys.argv) > 1 else "/tmp/codans-spike/hooks.jsonl"
OUT = sys.argv[2] if len(sys.argv) > 2 else "/tmp/codans-spike/tail.jsonl"
POLL = 0.02


def now_ms():
    return int(time.time() * 1000)


def blocks(content):
    if isinstance(content, str):
        return [{"type": "text(str)", "len": len(content)}]
    out = []
    for b in content or []:
        kind = b.get("type")
        entry = {"type": kind}
        if kind == "text":
            entry["len"] = len(b.get("text", ""))
        elif kind == "thinking":
            entry["len"] = len(b.get("thinking", ""))
        elif kind == "tool_use":
            entry["id"] = b.get("id")
            entry["name"] = b.get("name")
        elif kind == "tool_result":
            entry["tool_use_id"] = b.get("tool_use_id")
            c = b.get("content")
            entry["len"] = len(c) if isinstance(c, str) else len(json.dumps(c))
        out.append(entry)
    return out


def describe(raw):
    try:
        d = json.loads(raw)
    except ValueError:
        return {"type": "_unparsed", "len": len(raw)}
    rec = {k: d.get(k) for k in ("type", "subtype", "uuid", "parentUuid", "isSidechain")}
    rec["keys"] = sorted(d.keys())
    msg = d.get("message")
    if isinstance(msg, dict):
        rec["role"] = msg.get("role")
        rec["msg_id"] = msg.get("id")
        rec["stop_reason"] = msg.get("stop_reason")
        rec["blocks"] = blocks(msg.get("content"))
    return rec


def main():
    out = open(OUT, "a")
    hooks_pos = 0
    files = {}  # path -> {"pos": int, "exists": bool, "buf": bytes}

    def log(rec):
        out.write(json.dumps(rec) + "\n")
        out.flush()

    while True:
        if os.path.exists(HOOKS):
            with open(HOOKS, "rb") as f:
                f.seek(hooks_pos)
                data = f.read()
            end = data.rfind(b"\n") + 1
            for line in data[:end].splitlines():
                hooks_pos_line = json.loads(line)
                path = hooks_pos_line["payload"].get("transcript_path")
                if path and path not in files:
                    exists = os.path.exists(path)
                    files[path] = {"pos": 0, "exists": exists, "buf": b""}
                    log({"seen": now_ms(), "meta": "watch", "file": os.path.basename(path),
                         "exists": exists, "from_event": hooks_pos_line["event"]})
            hooks_pos += end
        for path, st in files.items():
            if not os.path.exists(path):
                continue
            if not st["exists"]:
                st["exists"] = True
                log({"seen": now_ms(), "meta": "created", "file": os.path.basename(path)})
            with open(path, "rb") as f:
                f.seek(st["pos"])
                data = f.read()
            if not data:
                continue
            seen = now_ms()
            end = data.rfind(b"\n") + 1
            if end == 0:
                # A line without its newline: a partial write. Log it once per size.
                if len(data) != st.get("partial"):
                    st["partial"] = len(data)
                    log({"seen": seen, "meta": "partial", "file": os.path.basename(path),
                         "offset": st["pos"], "bytes": len(data)})
                continue
            offset = st["pos"]
            for line in data[:end].split(b"\n")[:-1]:
                rec = describe(line)
                rec.update({"seen": seen, "file": os.path.basename(path), "offset": offset,
                            "bytes": len(line) + 1})
                log(rec)
                offset += len(line) + 1
            st["pos"] += end
            st["partial"] = None
        time.sleep(POLL)


if __name__ == "__main__":
    main()
