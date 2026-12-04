#!/usr/bin/env python3
"""Join the spike logs and print timings. It prints numbers only, no message text.

For each turn it finds when the words of the final assistant text first reached
the terminal (pane.jsonl) and compares that with the hook times (hooks.jsonl)
and the times at which the tailer saw the transcript lines (tail.jsonl).
"""
import base64
import collections
import json
import re
import sys

D = sys.argv[1] if len(sys.argv) > 1 else "/tmp/codans-spike"
ANSI = re.compile(r"\x1b\[[0-9;?<=>]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[@-_]")


def load(name):
    with open(f"{D}/{name}") as f:
        return [json.loads(line) for line in f]


def tokens(text):
    out = []
    for run in re.findall(r"[A-Za-z0-9]{4,}|[一-鿿]+", text):
        if re.match(r"[一-鿿]", run):
            out += [run[i:i + 2] for i in range(0, len(run) - 1, 2)]
        else:
            out.append(run)
    return out


actions, hooks, tail, pane = (load(n) for n in
                              ("actions.jsonl", "hooks.jsonl", "tail.jsonl", "pane.jsonl"))
chunks = [(c["t"], ANSI.sub("", base64.b64decode(c["b64"]).decode("utf-8", "replace")))
          for c in pane]

# Final assistant text of each turn, read from the transcripts. Used only for matching.
texts = {}  # uuid -> text
for path in sorted({h["payload"]["transcript_path"] for h in hooks}):
    with open(path) as f:
        for line in f:
            d = json.loads(line)
            if d.get("type") == "assistant":
                for b in d["message"]["content"]:
                    if b["type"] == "text":
                        texts[d["uuid"]] = b["text"]


def terminal_times(text, prompt, start, end):
    """First time each word of `text` reaches the terminal between start and end.

    The TUI draws diffs, so some words never appear as one run of bytes; those
    words are skipped. Words of the prompt are skipped because the TUI echoes it.
    """
    toks = [t for t in tokens(text) if t not in prompt]
    window = [(t, s) for t, s in chunks if start <= t <= end + 2000]
    times = []
    for tok in toks:
        times.append(next((t for t, s in window if tok in s), None))
    return toks, times


def first_of(times):
    return next((t for t in times if t is not None), None)


enters = [a for a in actions if a["action"] == "enter"]
stops = [h["t"] for h in hooks if h["event"] in ("Stop", "SessionEnd")]
print("turn | enter->UPS hook | enter->user line | enter->first text on tty | "
      "tty first word->last word | last word on tty->assistant line | "
      "enter->assistant text line | assistant line->Stop hook | words matched | "
      "tty chunks with new words")
for e in enters:
    t0 = e["t"]
    t1 = min([s for s in stops if s > t0], default=None)
    if t1 is None:
        continue
    ups = next((h["t"] for h in hooks if h["event"] == "UserPromptSubmit" and h["t"] >= t0), None)
    if ups is None or ups > t1:
        continue
    lines = [l for l in tail if "meta" not in l and t0 <= l["seen"] <= t1 + 500]
    user = next((l["seen"] for l in lines if l["type"] == "user"), None)
    final = [l for l in lines if l["type"] == "assistant"
             and any(b["type"] == "text" for b in l["blocks"])]
    if not final:
        continue
    last = final[-1]
    # Search after the last tool result so that tool output is not matched.
    after = max([l["seen"] for l in lines if l["type"] == "user"
                 and any(b["type"] == "tool_result" for b in l["blocks"])], default=t0)
    prompt = next(h["payload"]["prompt"] for h in hooks
                  if h["event"] == "UserPromptSubmit" and h["t"] >= t0)
    toks, times = terminal_times(texts[last["uuid"]], prompt, after, t1)
    stop = next(h["t"] for h in hooks if h["event"] == "Stop" and h["t"] >= t0)
    seen = sorted(t for t in times if t is not None)
    if not seen:
        tty = "n/a | n/a | n/a"
    else:
        # One early word can match other screen content; wait for the third word.
        first, done = seen[min(2, len(seen) - 1)], seen[-1]
        q = [seen[min(len(seen) - 1, int(len(seen) * p))] - first for p in (.25, .5, .75, .9)]
        tty = (f"{first - t0} | {done - first} (25/50/75/90% of words: {q[0]}/{q[1]}/{q[2]}/{q[3]}) | "
               f"{last['seen'] - done}")
    print(f'{e["label"]} | {ups - t0} | {user - t0} | {tty} | {last["seen"] - t0} | '
          f'{stop - last["seen"]} | {len(seen)}/{len(toks)} | {len(set(seen))}')

print()
print("transcript line types:")
counts = collections.Counter((l["file"][:8], l["type"] + (":" + l["subtype"] if l.get("subtype") else ""))
                             for l in tail if "meta" not in l)
for (f, t), n in sorted(counts.items()):
    print(f"  {f} {t}: {n}")
print("partial (no newline) reads:", sum(1 for l in tail if l.get("meta") == "partial"))
sizes = collections.Counter()
for l in tail:
    if "meta" not in l:
        sizes[l["type"]] += l["bytes"]
print("bytes by type:", dict(sizes.most_common()))
print()
print("hook payload fields:")
fields = {}
for h in hooks:
    fields.setdefault(h["event"], set()).update(h["payload"].keys())
for ev, ks in fields.items():
    print(f"  {ev}: {', '.join(sorted(ks))}")
