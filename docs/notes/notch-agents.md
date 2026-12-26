# Notch agents and the developer activity API

Eave 2.6 · Notch Platform, agents stream. The decisions are in [ADR 0020](../adr/0020-agent-activity-api.md).

## What shipped

- **`eave://` activity API.** Local tools report runs with `eave://activity?id=…&status=running|waiting|done|failed&title=&detail=&project=&source=claude-code|codex|terminal|other&progress=0..1`. They clear one with `eave://activity/clear?id=…`.
  - The route is display-only. Every field is untrusted, sanitized and capped.
  - Updates are rate-limited to 20 a second and coalesced per run.
  - At most 50 runs are kept, each with up to 50 timeline events.
  - Runs are in memory only, and nothing is logged.
- **Background delivery.** `open -g` keeps Eave in the background with no window. The app delegate installs its own get-URL Apple Event handler, because SwiftUI otherwise reopens the Today window for each URL (tested in a throwaway SwiftUI app; see the ADR).
- **Closed tab.** `AgentActivityProvider` publishes at most one activity:
  - **Waiting** is critical: "Claude needs you · Eave", with "+N" when other runs are active.
  - **Running** is live: the source symbol and the turn's elapsed time, plus "+N".
  - **A completion** shows for 10 seconds: a green checkmark or a red X.
  - Clicking it opens the Agents module.
- **Agents module.**
  - Runs are grouped by project, with waiting first.
  - Each row shows its status (shape and color), title, source, latest detail, and elapsed time or duration.
  - A chevron expands the run's timeline, newest first.
  - Clear a run from its hover action, context menu or VoiceOver action. **Clear Finished** clears every done and failed run.
  - Finished runs move to a collapsed **Earlier** list after 2 minutes.
  - The **?** button, or an empty module, shows short set-up steps and a link to this note.
- **Lifetimes.**
  - Running and waiting runs with no update for 30 minutes become stale.
  - Every run is removed 2 hours after its last update.
  - One one-shot timer fires at the next phase change, only between `notchDidStart()` and `notchDidStop()`. Nothing polls.
- **Notifications.** On by default, under Settings → Notch → Agents, with a toggle per source.
  - They're posted for waiting, done and failed, only while Eave isn't frontmost.
  - They use the existing permission, and never ask for it. The cap is 6 a minute.
  - Identifiers are `eave.agent.<id>`.
  - A "needs you" notification is withdrawn when the run resumes.
  - Clicking one opens the Agents module.
- **Settings → Notch → Agents.**
  - Show agent runs on the closed tab.
  - Notifications, and the per-source toggles.
  - Clear All Runs.
- **Scripts.**
  - `scripts/eave-activity`: a POSIX sh reporter. It also has `claude-hook` and `codex-notify` modes.
  - `scripts/eave-run -- <command…>`: reports a command's run and keeps its exit code.
  - `scripts/claude-code-hooks.example.json`: example Claude Code hooks.

Pure logic is in `Sources/EaveDomain/AgentRuns.swift`: `AgentActivityURL`, `AgentUpdateGate`, `AgentRunBook`, `AgentTabSummary`, `AgentProjectGroup`, `AgentNotificationPlan` and `AgentNotificationBudget`.

## Skipped

- **Approving or answering from the notch.** It needs a trusted return channel to the tool. A URL can't prove who sent it (ADR 0020).
- **Prompt and reply text.** The hooks never send prompts or assistant messages. Titles come from the Claude Code session title when one is set.
- **`idle_prompt`.** It fires a minute after every finished turn, so it would turn each done run into "needs you". Add `idle_prompt` to the Notification matcher if you want it anyway.

## Tests

`Tests/EavePhaseZeroTests/NotchAgentsTests.swift`, 44 tests in five suites. Run them with `./scripts/swift-local.sh test --filter NotchAgents`.

- **`NotchAgentsURLTests`** covers parsing and sanitizing:
  - routes, schemes and paths
  - ID rules
  - bad, missing and uppercase statuses
  - unknown keys and sources, and repeated keys
  - progress clamping, NaN and infinity
  - the 4,096-character URL cap and the 32-item cap
  - character caps with an ellipsis
  - controls and newlines
  - bidi overrides, isolates and zero-width characters
  - emoji ZWJ and flag sequences, and CJK and accented text
  - stacked combining marks
  - shell, HTML and file-URL injection text kept as inert text
- **`NotchAgentsGateTests`** covers the rate gate:
  - the burst of 20
  - coalescing per run
  - a clear superseding pending updates
  - the sustained rate over a second
  - the pending cap
  - release order
- **`NotchAgentsRunBookTests`** covers the run book, with an injected clock:
  - timelines
  - status-less updates
  - the 2-minute collapse and 2-hour removal
  - the 30-minute stale state, and a heartbeat keeping a run fresh
  - pruning
  - a turn restarting
  - the 50-event and 50-run caps, finished runs evicted first
  - clearing
  - the next phase-change time
- **`NotchAgentsPresentationTests`** covers presentation:
  - tab priority and "+N"
  - the completion cue ending
  - stale runs leaving the tab
  - project grouping and the Earlier list
  - notification decisions and wording
  - the notification budget
  - duration phrasing
- **`NotchAgentsScriptTests`** runs the real scripts with `EAVE_ACTIVITY_OPEN=echo`:
  - percent-encoding round-trips through the parser
  - clear
  - a Claude Code `Notification` hook
  - an unsafe session ID that sends nothing
  - Codex `notify`
  - oversize arguments cut on a UTF-8 boundary
  - `eave-run` keeping exit code 3 and reporting it

## Installing (opt-in)

Nothing has been changed in `~/.claude` or `~/.codex`. To opt in:

1. **Turn on the module.** Settings → Notch → Modules: show **Agents**. It's hidden by default. Optionally review Settings → Notch → Agents.
2. **Claude Code.** Merge the `hooks` object from `scripts/claude-code-hooks.example.json` into `~/.claude/settings.json`, or a project's `.claude/settings.json`.
   - If you already have hooks for the same events, add the handler to the event's existing array.
   - The commands point at `$HOME/Projects/Eave/scripts/eave-activity`. Change that if the repository lives elsewhere.
   - Run `/hooks` in Claude Code to confirm they're loaded.
3. **Codex.** Add this line to `~/.codex/config.toml`, user level only. Codex runs it without a shell, so use an absolute path:

   ```toml
   notify = ["/path/to/Eave/scripts/eave-activity", "codex-notify"]
   ```

   Codex reports only finished turns, so Codex runs appear as done.
4. **Terminal commands.** Put `scripts` on your `PATH`, or alias it, and run long commands as `eave-run -- swift test`. Add `--title` or `--project` to override the defaults. The default title is the command name plus a subcommand-like second word, never other arguments.
5. **By hand.** Run `scripts/eave-activity --id demo --status waiting --title "Demo" --project Eave --source other`, then `scripts/eave-activity --clear --id demo`.

`eave-activity` sends nothing while Eave isn't running. Set `EAVE_ACTIVITY_LAUNCH=1` to let a report launch it in the background. The Claude hook keeps two tiny marker files per session in `$TMPDIR/eave-activity`: a pending permission, and the last heartbeat.

## Manual checks

Claude couldn't do these:

1. **Background delivery.** With Eave running behind another app, and the Today window closed, run `scripts/eave-activity --id t1 --status running --project Demo`. Eave must stay in the background, open no window, and not appear frontmost. The closed tab should show the running activity. Repeat with the Today window open but behind another app: it must not come forward.
2. **Cold launch.** Quit Eave, then run `EAVE_ACTIVITY_LAUNCH=1 scripts/eave-activity --id t2 --status waiting`. Eave launches in the background, opening the Today window as any launch does, and shows "Agent needs you".
3. **Tab states.** Check each of these:
   - **Waiting:** orange bubble, "… needs you · project", "+N" with several runs.
   - **Running:** the elapsed time ticks while visible.
   - **Done or failed:** a checkmark or X for about 10 seconds.
   - A timer running alongside: the agent activity sits beside it, or wins when waiting.
4. **Notifications.** With another app frontmost:
   - Waiting, done and failed each notify, and waiting plays a sound.
   - Nothing notifies while Eave is frontmost.
   - Clicking a notification opens the Agents module.
   - Per-source toggles silence that source.
   - A "needs you" notification disappears from Notification Center after the run resumes.
5. **Claude Code hooks**, after opting in:
   - Submitting a prompt shows running.
   - A permission prompt shows "Claude needs you" at once, and approving returns to running after the next tool.
   - The end of a turn shows done.
   - A worktree session reports the main repository's name.
6. **`eave-run`.** `eave-run -- sh -c 'sleep 3; exit 2'` shows running, then failed with "Exited with 2 after 3 s". `echo $?` prints 2. Ctrl-C during `eave-run -- sleep 30` reports "Interrupted".
7. **VoiceOver.**
   - Tab labels read as "Claude Code needs you in Eave, and 1 more run" and "… running in Eave, started at 3:45 PM".
   - Module rows read their title, source, status, detail and start time.
   - The timeline and the Clear actions are reachable.
8. **Keyboard.** Tab through the module's Clear Finished, help, row Clear and timeline buttons, and the Earlier disclosure.
9. **Display settings.** Under Reduce Motion, expanding and clearing don't animate. Increase Contrast and Reduce Transparency stay legible.
10. **Idle cost.** With no runs, nothing should wake Eave. With a running run and the notch hidden, Activity Monitor should show no steady CPU from Eave.

## For the coordinator

- **Edit outside my files.** `Sources/Eave/ProductivityApp.swift` has two small changes:
  - `applicationWillFinishLaunching(_:)` installs the get-URL Apple Event handler, and `handleGetURL(_:withReply:)` forwards to the existing `application(_:open:)`.
  - `userNotificationCenter(_:didReceive:)` opens the Agents module for a clicked `eave.agent.` notification.
- **Gallery surfaces to add,** each with a `NotchController.preview` whose `agents` received fixture URLs at render time. Send the fixtures inside the surface's content closure, because completion cues last only 10 seconds:
  - `agents-module`: waiting, running, done, failed and stale runs across three projects.
  - `agents-empty`: the set-up state.
  - `agents-tab-waiting`, 156 points wide.
  - `agents-tab-running`, 112 points wide.
  - `agents-tab-done`, 32 points wide.
- **ADR index.** ADR 0020 needs an entry in `docs/adr/README.md`.
- **Hidden by default.** The Agents module stays hidden, per ADR 0017.
