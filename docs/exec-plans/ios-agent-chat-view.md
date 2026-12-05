# iOS agent chat view, phase 1

Design: [iOS companion, "Agent conversation as a chat"](../design-docs/ios-companion.md#agent-conversation-as-a-chat), decisions D82–D85. Spike and measurements: `scripts/spikes/agent-transcript/RESULTS.md`.

## Agreed behavior

- macOS shows an agent pane as a terminal, as before. The phone shows it as a chat by default, with a toolbar button to switch to the terminal.
- A session started on either side shows on the other in that side's form.
- Phase 1 is read-only: the chat lists prompts, answers (Markdown), tool calls with output and diff, and interruptions. Input uses the existing message bar, compose card, Stop and reply buttons.
- Claude Code on a local project only. Anything else shows the terminal.
- No hook is installed and the user's Claude Code settings are not touched.

## Implementation

1. `CodansCore/Agents`: `AgentTranscriptItem`, `ClaudeTranscriptDecoder`, `AgentTranscriptFile` (tail, page back, read forward), `ClaudeSessionLocator`.
2. `CodansIPC`: `agent.attachTranscript` (streaming) and `agent.readTranscript`, both `.readOnly`; protocol minor 5.
3. Mac app: `AgentTranscriptService` and its stream session, routed in `MethodRouter`, built in `CodansApp` from the catalog and the foreground-job registry.
4. CLI: `codans agent transcript`, for checking the Mac side without a phone.
5. iOS: `RemoteClient.attachTranscript` / `readTranscript`, `TranscriptFeature`, `TranscriptView`, the toggle in `TerminalDetailView`, a demo conversation (`CODANS_DEMO_CHAT=1`).

## Not in phase 1

- Text while the agent writes: the record gets an answer when it is finished. Candidates are a live preview read from the pane's screen and the Stop hook's `last_assistant_message`.
- Native permission prompts (a `PermissionRequest` hook); the reply buttons of D73 cover them for now.
- Other agents (Codex and the rest need their own decoders), remote projects, the iPad split layout.
- Starting an agent without a terminal seat, so a pane on screen on the Mac is not laid out for the phone.

## Validation

- Unit tests listed in the design doc's testing plan, run on the Mac mini.
- `make mac-build`, `make ios-build`.
- By hand: `codans agent transcript` against a live Claude Code pane; the chat on a paired phone or simulator.
