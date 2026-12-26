# 0020 · Agent activity API

Accepted December 23, 2026, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md), which registers the `eave` URL scheme, routes it to `AgentActivity.handle(_:)` and makes the route display-only, and on [0002](0002-live-timer-completion-delivery.md) for local notification delivery.

## Context

Developers run Claude Code, Codex and long terminal commands all day. They want the notch to show when a run is working, when it needs them, and when it finishes, without watching each terminal. Local tools need a way to report runs that works from a shell hook in a few milliseconds and needs no daemon, socket, helper or entitlement. ADR 0017 already registers `eave://` for this.

Any app, web page or document on the Mac can open a `eave://` URL. Every value it carries is untrusted, it can arrive at any rate, and macOS delivers it whether or not Eave is running.

## Decision

### The route

```
eave://activity?id=<run id>&status=running|waiting|done|failed&title=&detail=&project=&source=claude-code|codex|terminal|other&progress=0..1
eave://activity/clear?id=<run id>
```

- `id` is required: 1 to 128 characters from `A–Z a–z 0–9 . _ : -`. Anything else rejects the URL. Claude Code session IDs, Codex thread IDs and the IDs `scripts/eave-run` makes all fit.
- `status` is optional. A new run without one is `running`, and an update without one keeps the current status. Any other value rejects the URL rather than guessing.
- `source` is optional. Unknown values become `other`.
- `progress` must parse as a finite number and is clamped to 0…1. Anything else is ignored.
- Unknown keys are ignored. For a repeated key, the first value wins. At most 32 query items are read, and URLs over 4,096 characters are rejected.
- Hosts and paths other than `activity` and `activity/clear` are ignored.

`AgentActivityURL` in `EaveDomain` parses and sanitizes it, and is tested.

### Display-only

`eave://` input never triggers an action. It can't run commands, open files, URLs or apps, write provider or local data, change settings, move keyboard focus, open or select a notch module, open a window, or navigate. It can only add, update or clear the in-memory runs that the Agents module and the closed tab show, and post a local notification that the person turned on. Runs are in memory only and are gone at quit.

Replies from the notch (approving a Claude Code permission prompt or answering a question) are **skipped**. They would need a trusted return channel to the tool: an authenticated socket or helper, with a way to prove which process asked. A URL can't provide that, and anything that could approve an agent's action from an untrusted URL is a remote-control hole.

### Sanitizing

Every text field is cleaned before it's stored:

- Control characters, line and paragraph separators, and the bidirectional overrides and isolates (U+202A–U+202E, U+2066–U+2069, U+200E, U+200F, U+061C) are removed or turned into spaces, so a title can't reorder or spoof the text around it. Other format characters are removed except the zero-width joiner, so emoji sequences survive.
- A grapheme cluster with more than 16 scalars is dropped, which defeats stacked combining marks.
- Runs of whitespace collapse to one space, the ends are trimmed, and an empty field becomes absent.
- Lengths are capped in characters: title 80, detail 200, project 60. A longer value is cut and ends with "…".

### Limits

- **Rate.** A token bucket admits 20 updates per second overall, with a burst of 20. Beyond that, updates are coalesced per run: the newest value of each field wins, a clear supersedes pending updates for its run, and the coalesced update is applied when the bucket refills. At most 50 runs can be waiting at once; beyond that, new runs are dropped until the queue drains. `AgentUpdateGate` in `EaveDomain` implements this and is tested.
- **Runs.** At most 50 runs are kept. A new run beyond that evicts the oldest finished run, or else the run with the oldest report, which is the stalest active one.
- **Timeline.** Each run keeps up to 50 events: status changes and new details. The oldest is dropped first.

### Lifetimes

`AgentRunBook` in `EaveDomain` holds the runs, and is tested with an injected clock.

- **Done and failed** runs show in full for 2 minutes, then collapse into an Earlier list in the module. They're removed 2 hours after their last update.
- **Running and waiting** runs with no update for 30 minutes become stale. They leave the closed tab, show as stale in the module, and are removed 2 hours after their last update. A run that's waiting for 30 minutes stops claiming the tab: after that long, the notification and the module are enough.
- A run that finished and then reports `running` again (the next prompt in the same Claude Code session) starts a new turn: its elapsed time restarts and its timeline continues.

### Closed tab

`AgentActivityProvider` publishes at most one activity, so agents never take both of the tab's slots:

- **Waiting** is `critical` and 156 points wide: "Claude needs you · Eave".
- **Running** is `live` and 112 points wide: the source symbol and the elapsed time of the current turn. The elapsed time is `Text(timerInterval:)`, which redraws only while the tab is on screen.
- **A completion** is `ambient` and 32 points wide for 10 seconds: a green checkmark or a red X. The project shows only on the floating tab and to VoiceOver, because a project name doesn't fit beside the deadline signal at 72 points.
- With more than one active run, the activity shows the most recent waiting run, or else the most recently started running one, and adds "+N" for the others.

Clicking it opens the Agents module, through the existing activity click path. That's a click by the person, not by the URL.

### Notifications

Optional and on by default. A run that becomes waiting, done or failed posts a local notification when all of these hold:

- Eave isn't frontmost.
- The notification permission Eave already asks for is granted. No new permission is requested.
- That source's toggle is on (Settings → Notch → Agents).
- Fewer than 6 agent notifications were posted in the last minute (`AgentNotificationBudget`), so a flood of runs can't flood Notification Center.

Identifiers are `eave.agent.<run id>`, so a run's newer notification replaces its older one. When a waiting run resumes, or a run is cleared, its delivered notification is withdrawn. Only waiting plays a sound.

Clicking one brings Eave forward (the system default), and the app delegate opens the Agents module when the notch is on and the module is shown. That's the person's click, not the URL's.

### Logging

Nothing is logged: no URLs, IDs, titles, details or projects, and no counts of rejected URLs.

### Background delivery

An `open -g "eave://…"` must leave Eave in the background, open no window and activate nothing.

Tested on macOS 27.2 with a throwaway SwiftUI app built like Eave (a `Window` scene, a `MenuBarExtra`, `Settings`, and an `NSApplicationDelegateAdaptor` implementing `application(_:open:)`): with the window closed, a URL sent with `open -g` stayed inactive, but **SwiftUI reopened the `Window` scene** before the delegate method ran. SwiftUI routes URL events to scenes, and a `Window` scene with no `handlesExternalEvents` matching claims them.

The fix is the smallest change in the delegate: in `applicationWillFinishLaunching(_:)` it installs its own `kInternetEventClass`/`kAEGetURL` Apple Event handler, which replaces the one SwiftUI relies on, and passes each `eave` URL to `AgentActivity.handle(_:)`. In the same test app that handler left the app inactive with no window, both when running and on a cold launch. A cold launch opens the Today window like any launch, as ADR 0013 notes for intents. Eave has no other URL scheme (Google sign-in uses a loopback redirect), so nothing else depended on SwiftUI's routing.

### Scripts

- `scripts/eave-activity` is a POSIX shell script that percent-encodes its arguments, cuts them on a character boundary so the URL stays under the cap, and runs `open -g "eave://activity?…"`. It prints nothing and always exits 0. It sends nothing when Eave isn't running, unless `EAVE_ACTIVITY_LAUNCH=1`, so hooks don't relaunch a Eave that the person quit. Its `claude-hook` and `codex-notify` modes read the Claude Code hook JSON on stdin or the Codex `notify` JSON argument with `plutil`, and send only the session or thread ID, the status, the project (the repository name for the working directory, also from a git worktree) and fixed detail text. Prompts and assistant messages are never sent.
- `scripts/eave-run -- <command…>` posts running, runs the command, posts done or failed with the exit code and duration, and exits with the command's status.
- `scripts/claude-code-hooks.example.json` hooks `UserPromptSubmit` (running), `PermissionRequest` and `Notification` for `permission_prompt` and `elicitation_dialog` (waiting), `PostToolUse` (back to running after a permission prompt, and a heartbeat every 5 minutes so long turns don't go stale), `Stop` (done), `StopFailure` (failed) and `SubagentStop` (a timeline detail). `idle_prompt` is left out: it fires a minute after every finished turn, so it would turn each done run into "needs you". The hooks run synchronously with a 5-second timeout, so a permission marker is written before the next tool's `PostToolUse` reads it, and every command ends in `>/dev/null 2>&1; exit 0`, so a hook can never block or steer Claude.
- A Codex `notify` example: Codex calls a program with one JSON argument after each turn (`agent-turn-complete`), which becomes done.
- Nothing is installed automatically: [notch-agents.md](../notes/notch-agents.md) has the opt-in steps.

## Alternatives considered

- **A local socket or XPC helper.** It could carry replies, but it needs a helper or listener, an authentication story, and a new ADR for a long-lived listener. A URL needs nothing running.
- **A distributed notification.** Any process can post one too, so it's no more trusted, and it doesn't launch Eave.
- **Logging rejected URLs for debugging.** Untrusted text in the log is the problem the route avoids.
- **`handlesExternalEvents(matching: [])` on the scenes.** It edits every scene, and SwiftUI's handling of a `Window` scene is undocumented. Replacing the Apple Event handler is explicit and was tested.

## Consequences

- The Agents module is hidden by default (ADR 0017). The person turns it on in Settings → Notch → Modules.
- Any app or page can make the notch show a fake "needs you" activity. That's the cost of an unauthenticated display route: it's limited to text in the notch and a notification, and the 30-minute staleness and caps bound it.
- Approvals from the notch need a separate decision with a trusted channel.
