# Spike: mirror an interactive Claude Code session from hooks and the session JSONL

Question: can a Claude Code session that runs as a normal TUI in a terminal be shown live as a
structured chat on another device, if we (a) get the session id and transcript path from hooks and
(b) tail the session JSONL?

Short answer: yes for structure and for turn-level sync. No for token streaming: the JSONL gets an
assistant message only when the message is complete.

## Setup

| Item | Value |
|---|---|
| Claude Code | 2.1.336, model `claude-opus-5-5`, effort medium |
| Run date | 2026-12-04 |
| Terminal | tmux 3.8, private server (`tmux -L codans-spike`), detached session, 120x40 |
| Command | `claude --settings /tmp/codans-spike/settings.json --permission-mode default` |
| Environment | `env -i` with `HOME`, `USER`, `SHELL`, `TERM`, `LANG`, `PATH` only |
| Hook log | `hook_logger.py`, one JSON line for each hook call |
| Terminal log | `tmux pipe-pane` into `pane_logger.py`, one timestamp for each chunk of bytes |
| Transcript log | `tailer.py`, 20 ms poll, structure of each new line, no text |
| Analysis | `analyze.py` joins the four logs |

The user's global settings stayed as they were. Raw logs are in `/tmp/codans-spike/`.

Clock resolution: hook times include the start of a Python process (about 50 to 100 ms). Transcript
times have the 20 ms poll error. Terminal times are the arrival time of a chunk in the pipe.

## Timings

All values are milliseconds. "Enter" is the time of the `send-keys Enter` call.

### Per turn

| Turn | Input | Enter → UserPromptSubmit hook | Enter → `user` line | Enter → first answer text on terminal | Terminal first → last answer word | Last answer word on terminal → `assistant` text line | Enter → `assistant` text line | `assistant` line → Stop hook | Terminal chunks that carry answer text |
|---|---|---|---|---|---|---|---|---|---|
| B, prompt 1 | paste | 157 | 300 | 8619 | 0 | 114 | 8733 | 23 | 1 |
| C, prompt 2 | paste | 180 | 303 | 30645 | 0 | 146 | 30791 | 14 | 1 |
| D, prompt 3 | typed | 173 | 310 | n/a (2-character answer) | n/a | n/a | 1186 | 35 | n/a |
| E, after `/clear` | paste | 180 | 309 | 1866 | 0 | 142 | 2008 | 46 | 1 |
| G, prompt 4 | paste | 157 | 272 | 4907 | 6672 | 122 | 11701 | 28 | 21 |

Turn C includes 18.2 s of wait for the permission answer.

For turn G the answer words reached the terminal at these offsets from the first word:
25 % at 1127, 50 % at 2376, 75 % at 4363, 90 % at 5883, 100 % at 6672.
The transcript had no line for the answer during this time.

### A. Session start

| Event | Offset |
|---|---|
| Trust dialog accepted → SessionStart hook | 1144 |
| SessionStart hook → transcript file exists | 15107 (the file did not exist until the first prompt) |
| Prompt 1 Enter → transcript file exists | 192 |
| Prompt 1 UserPromptSubmit hook → transcript file exists | 35 |

### C. Tool call with permission prompt

Offsets from the Enter of prompt 2.

| Event | Offset |
|---|---|
| PreToolUse hook, Bash | 4336 |
| PreToolUse hook, Read | 4360 |
| Permission dialog drawn on terminal | 4366 |
| `assistant` lines with `tool_use` (Bash, Read) in JSONL | 4482 |
| PermissionRequest hook, Bash | 4645 |
| PostToolUse hook, Read (`duration_ms` 9) | 4645 |
| `user` line with `tool_result` for Read | 4770 |
| Notification hook, `notification_type: permission_prompt` | 10795 (6.4 s after the dialog) |
| Approve key (`Enter`, cursor on "1. Yes") | 22550 |
| PostToolUse hook, Bash (`duration_ms` 872) | 23586 (1036 after approve) |
| `user` line with `tool_result` for Bash | 23705 (119 after PostToolUse) |
| `assistant` text line | 30791 |
| Stop hook | 30805 |

### E. `/clear`

Offsets from the Enter of `/clear`.

| Event | Offset |
|---|---|
| SessionEnd hook, `reason: clear`, old session id | 162 |
| SessionStart hook, `source: clear`, new session id and new transcript path | 384 |
| New transcript file exists | 411 |
| First lines in the new file (2 `user` lines for the command, 1 `system:local_command`) | 516 |

## JSONL line types

Two transcript files, 150 lines, 997 kB in total after five prompts.

| `type` (`:subtype`) | Session 1 | Session 2 (after `/clear`) | Bytes, both |
|---|---|---|---|
| `attachment` | 21 | 16 | 604078 |
| `api-request-blob` | 5 | 3 | 166300 |
| `api-request-shape` | 1 | 1 | 160417 |
| `assistant` | 7 | 3 | 26012 |
| `user` | 5 | 4 | 10968 |
| `api-request` | 4 | 2 | 10532 |
| `system:stop_hook_summary` | 3 | 2 | 6862 (all `system`) |
| `system:turn_duration` | 3 | 2 | |
| `system:local_command` | 0 | 1 | |
| `cost-state` | 1 | 2 | 2519 |
| `data-flow-records` | 7 | 3 | 2169 |
| `session-owner` | 5 | 3 | 1608 |
| `last-prompt` | 5 | 3 | 1434 |
| `file-history-snapshot` | 3 | 3 | 1416 |
| `atis-latch` | 5 | 3 | 792 |
| `mode` | 5 | 3 | 664 |
| `permission-mode` | 5 | 0 | 525 |
| `ai-title` | 4 | 1 | 507 |
| `derived-from` | 0 | 1 | 183 |
| `tools-used` | 1 | 0 | 97 |

Notes on the lines:

- Only `user`, `assistant`, `system` and `attachment` lines have `uuid`, `parentUuid` and
  `isSidechain`. All other types are metadata without these fields. `isSidechain` was `false` on
  every line.
- `user`, `assistant` and `system` lines are about 4 % of the bytes. One `attachment` line was
  130 kB. A tailer must read large lines and drop most of them.
- One API message becomes one line for each content block. A reply with thinking and text is two
  `assistant` lines with the same `message.id`, linked by `parentUuid`. Both lines appeared in the
  same poll. Two parallel `tool_use` blocks are also two lines.
- `thinking` blocks have an empty `thinking` string and a `signature`. The transcript does not
  contain the thinking text.
- Each `tool_result` is a `user` line with a `tool_result` block that has the `tool_use_id`.
- The prompt is a `user` line with string content. Pasted and typed prompts have the same fields
  and the same values (`promptSource: typed`, `origin.kind: human`).
- `/clear` writes two `user` lines with string content (command wrapper text, one has `isMeta`)
  and one `system:local_command` line into the new file. A chat view must filter these.
- The tailer never read a line without its newline (0 partial reads at 20 ms).

## Hook payload fields

All events have `cwd`, `hook_event_name`, `scratchpad_dir`, `session_id`, `transcript_path`.
All events after SessionStart also have `prompt_id`.

| Event | More fields |
|---|---|
| SessionStart | `source` (`startup`, `clear`), `model` (only with `startup`) |
| UserPromptSubmit | `permission_mode`, `prompt` |
| PreToolUse | `effort`, `permission_mode`, `tool_input`, `tool_name`, `tool_use_id` |
| PermissionRequest | `effort`, `permission_mode`, `tool_input`, `tool_name` |
| PostToolUse | `duration_ms`, `effort`, `permission_mode`, `tool_input`, `tool_name`, `tool_response`, `tool_use_id` |
| Notification | `message`, `notification_type` |
| Stop | `background_tasks`, `effort`, `last_assistant_message`, `permission_mode`, `session_crons`, `stop_hook_active` |
| SessionEnd | `reason` (`clear`, `prompt_input_exit`) |

Hook calls seen: SessionStart 2, UserPromptSubmit 5, PreToolUse 2, PermissionRequest 1,
PostToolUse 2, Notification 1, Stop 5, SessionEnd 2.

## Answers

**A. Session mapping.** The SessionStart hook fires with `--settings` only; no global config change
is necessary. It fired 1.1 s after the trust dialog, with `source: startup`. `transcript_path` is
present, but the file does not exist at that time. The file appears only with the first prompt,
about 190 ms after Enter and 35 ms after the UserPromptSubmit hook. A tailer must accept a path
that does not exist yet.

**B. Input from the other side.** A bracketed paste plus Enter after 150 ms is accepted as one
prompt. The UserPromptSubmit hook fires about 160 to 180 ms after Enter and the `user` line is in
the JSONL about 300 ms after Enter. The assistant text reaches the JSONL only when the message is
complete, 114 to 146 ms after the terminal drew the last word and 14 to 46 ms before the Stop hook.
For short answers the terminal also draws the text in one chunk, so the mirror is about 0.1 s
behind the terminal.

**C. Tools and permission.** The `tool_use` lines are in the JSONL before the permission is
answered (about 120 ms after the dialog is drawn), so the other side can show the pending call.
The order was PreToolUse, dialog on terminal, `tool_use` lines, PermissionRequest hook. The
PermissionRequest payload has `tool_name` and `tool_input` (`command`, `description` for Bash). It
has no `tool_use_id` and, in this run, no permission-suggestion field; the join to the JSONL must
use `tool_name` plus `tool_input`, or the PreToolUse event just before it. The Notification hook
(`permission_prompt`) came 6.4 s after the dialog, so it is too late to be the trigger. Approval
with `Enter` on the default option "1. Yes" worked. The `tool_result` line appeared 119 ms after
the PostToolUse hook. A tool that needs no permission (Read) ran and got its `tool_result` line
while the Bash dialog was still open.

**D. Typed input.** A prompt typed key by key gives the same `user` line as a pasted prompt, with
the same field names and values. The JSONL cannot tell which side sent a prompt.

**E. Session change.** `/clear` fires SessionEnd (`reason: clear`) for the old session and then
SessionStart (`source: clear`) with a new `session_id` and a new `transcript_path`, 384 ms after
Enter. The new file is created immediately and gets the lines of the next prompt. The old file gets
no more lines. A mirror must follow SessionStart events, not a fixed path.

**F. Outside view.** `claude agents --json` lists the interactive foreground session. The fields
are `pid`, `sessionId`, `cwd`, `kind` (`interactive`), `status` (`idle` or `busy`), `name`,
`startedAt`. There is no `state` field. `--all` gave the same list. `~/.claude/sessions/` contains
`<pid>.json` and `<pid>.<hex>.key` for each live session; the file for the TUI's pid was present,
its `sessionId` was the id after `/clear`, and `status` changed to `busy` during a turn. Keys of
that file: `asksForConvertedSkills`, `cwd`, `entrypoint`, `kind`, `messagingSocketPath`, `name`,
`nameSince`, `nameSource`, `peerFeatures`, `peerProtocol`, `pid`, `pidDomain`, `procStart`,
`sessionId`, `startedAt`, `status`, `statusUpdatedAt`, `tmux`, `updatedAt`, `version`. Both files
were removed when the TUI exited. This gives a pid → session id map without hooks, but not the
transcript path.

**G. Long answer lag.** For a 2131-character answer the terminal showed the first words 4.9 s
after Enter and the last word 6.7 s later, in 21 chunks. The JSONL got the `assistant` lines 122 ms
after the last word. No partial or incremental line appeared during streaming. A JSONL mirror shows
nothing for the full 6.7 s, then the complete message. The lag grows with the length of the answer.

## Differences from the plan

- The user's settings have `defaultMode: auto` and allow `Bash(ls:*)`. To get the default mode and
  a Bash permission prompt without a change to global config, the run used
  `--permission-mode default` and the spike settings file has `permissions.ask: ["Bash"]`.
- The TUI ran with a clean environment (`env -i`) on a private tmux server, because the shell of
  the spike was itself inside an agent session and a Codans pane.
- Five prompts were sent, not four: prompts 1 to 4 and the small prompt after `/clear`.
- The answers were in Chinese for the short prompts (user instructions), so `analyze.py` matches
  CJK bigrams and Latin words of four or more characters. The TUI draws diffs, so the terminal
  "first/last word" times come from words that reached the terminal as one run of bytes
  (199 of 200 for turn G).
- The trust dialog's default option is "No, exit"; it needs `Down` then `Enter`.

## Files

| File | Purpose |
|---|---|
| `hook_logger.py` | Hook command: append event and payload to `hooks.jsonl` |
| `make_settings.py` | Write the `--settings` file |
| `start.sh` | Start the tailer and the TUI in tmux |
| `act.sh` | Send a paste, typed text or a key, and log the time |
| `pane_logger.py` | `pipe-pane` target: log terminal chunks with times |
| `tailer.py` | Tail the transcripts named by the hooks |
| `analyze.py` | Join the logs and print the timings |
