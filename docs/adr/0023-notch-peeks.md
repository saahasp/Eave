# 0023 · Notch peeks

Status: Accepted. Extends [0017](0017-notch-platform.md) and [0022](0022-island-notch.md).
Date: 2026-12-25

## Context

Live activities (ADR 0017) show ongoing state on the closed island: a timer, a meeting countdown, playback. Some
events are moments rather than states: a task was completed, a meeting starts now, an agent finished, the track
changed, the Mac went offline, headphones connected. Shown as activities they either linger or flash in a slot sized
for a count. Popular notch apps (Atoll's sneak peek, the iPhone's Dynamic Island alerts) instead widen the closed
notch for a few seconds with an icon and a short line, then shrink back. Eave had no general channel for that.

## Decision

A **peek** is a transient widening of the closed island: an icon in the left ear and a short label and text in the
right ear, for about 3–4 seconds, then the island returns to its activities.

- **Pure queue.** `NotchPeekQueue` (EaveDomain) holds at most one showing peek and four pending ones. Each request
  has a kind, a priority (low, normal, high), a duration, a coalescing key, a dedupe window and a maximum wait.
  - A request with the same coalescing key as the showing peek replaces it and restarts its time (rapid track skips
    show the last track once). One with the same key as a pending peek replaces it in place.
  - A request whose ID showed within its dedupe window is dropped (wake and unlock both fire; one welcome back).
  - A strictly higher priority request preempts the showing peek, which is dropped, not resumed.
  - Pending peeks older than their maximum wait are dropped, so nothing stale shows after the panel closes.
  - With more than four pending, the lowest priority, then the oldest, is dropped.
- **Never over an open panel.** While the panel shows (`presentation.module` set, or a stage that shows the panel),
  the notch is hidden for an hour or turned off, or the closed island can't be seen (`compactTabVisible` false,
  except under **Show only when an activity is running**, where the peek itself reveals it), the queue is blocked: the showing peek ends and pending peeks wait
  (up to their maximum wait). Opening the panel by hovering a peek ends it; clicking a peek opens its module.
- **Durations.** 3 s (connectivity, audio route), 3.5 s (tasks, tracks, agents), 4 s (meetings, deadlines, welcome
  back), plus the time a long title takes to scroll once (`NotchPeekTiming`), capped at 6 s.
- **Layout.** `NotchIslandLayout.peek(labelWidth:textWidth:maximumEar:)`: the left ear holds one glyph and the right
  ear the label and text, the text capped at 168 points and the ear at the display's per-ear maximum. Text widths are
  measured from font metrics in the app (never from rendered views), so the layout stays deterministic. Text that
  doesn't fit scrolls once as a marquee; under Reduce Motion it truncates. The island's existing ear-change spring
  morphs the width; Reduce Motion and **Animate** off snap it, as for every ear change (ADR 0022).
- **Rendering.** `NotchPeekCenter` (app) is owned by `NotchActivityCenter` as `peeks`. The closed tab draws the
  current peek in place of its activities. The center also publishes the showing peek as one critical activity
  (`eave.peek`) so **Show only when an activity is running** reveals the island for it; the tab never draws that
  activity itself.
- **VoiceOver.** Each peek is announced once as it shows, and is the island's accessibility value meanwhile.
- **Privacy.** While `presentation.privacyActive` is true a peek shows its icon and generic label only: no task,
  event, track, project or device names, artwork is replaced by a symbol, and the announcement is generic.
- **Sources.** Each is started only while its setting is on and the notch runs, and uses public APIs only:
  - Task completed: a new Google Tasks outbox entry that marks a task complete (local completions only).
  - Meeting: timed events from the calendar projection, "in 1 min" and "Now", one shot each.
  - Agent: a run turning to waiting, done or failed (ADR 0020 runs, in memory).
  - Track: `NotchMusic.nowPlaying` changing to a different title. Only while the now-playing reads run (the
    **Now playing** activity), so it adds no polling and never prompts for Automation.
  - Connectivity: `NWPathMonitor`, debounced 2 s, ignoring the first reading and the 10 s after wake. Back online
    also asks the Google outbox to send what's due (`GoogleWrites.activate()`, the same call activation and wake
    make), and the peek says how many changes are waiting.
  - Audio output: CoreAudio listeners on the default output device and the built-in device's data source
    (headphones plugged into the jack). Name and a symbol from the transport type.
  - Deadline: Google Tasks, Apple Reminders and Canvas items 60 and 15 minutes before a timed deadline, and at 11 PM
    for date-only ones, via `NotchDeadlineCountdown` on the same `DueWork.moment` as nudges. Each fires only within
    2 minutes of its moment, so launching or waking never floods stale countdowns, and its label counts the time
    actually left. Skipped while nudges are paused for the day.
  - Every source baselines existing state: a restored outbox, runs already reported, the track already playing in the
    first 10 seconds, the first network reading and the first audio route never peek.
  - Welcome back: `NSWorkspace.screensDidWakeNotification` and `sessionDidBecomeActiveNotification`, plus the
    undocumented `com.apple.screenIsUnlocked` distributed notification as an optional extra. After at least a minute
    away, shows the next meeting within 3 hours, otherwise the top Up next item.
- **Settings.** One toggle per kind under **Settings → Notch → Peeks**, stored as `notch.peek.<kind>`. All are on by
  default except welcome back, which fires on every unlock.

## Alternatives considered

- **Activities with a short `expires`.** The plug-in flash works this way, but an activity can't widen the island
  beyond its width class, has no queue, can't coalesce, and shows over nothing else.
- **A separate window under the notch** (Atoll's "standard" style). It reads as a notification, not the notch growing,
  and needs its own placement and click-through. The ears already morph.
- **Resuming preempted peeks.** It made sequences long and surprising; preempted peeks are dropped.
- **IOBluetooth connect notifications** for device names. They need the Bluetooth permission; CoreAudio's default
  output already names the device once it's in use.

## Consequences

The closed island briefly covers more of the menu bar while a peek shows, within the per-ear cap. Completions made on
another device aren't peeked. Track peeks need the now-playing activity on. The connectivity source calls the outbox's
existing dispatch on reconnect, which only sends entries already due.
