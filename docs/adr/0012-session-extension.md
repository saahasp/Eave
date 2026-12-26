# 0012 · Session extension and session intent

Accepted December 18, 2026. Extends [0002](0002-live-timer-completion-delivery.md) and [0005](0005-daily-focus-and-sizing.md) for the timer's time authority and notification identity, and [0007](0007-focus-history.md) for planned length in history.

## Context

A focus or break often needs a few more minutes. Before this change the only way to get them was to stop and start a new timer. That split one sitting into two history rows, lost the Pomodoro position and produced a second completion notification. Separately, an unlinked focus session had no way to say what it was for, although the timer and history already carry an objective.

## Decision

### Extension

`FocusTimer.extend(by:at:)` adds time to the **current** running or paused interval only.

- **Time authority.** A running interval gets a fresh anchor (boot ID, continuous-clock start and remaining) whose absolute wall deadline is the old deadline plus the extension. A paused interval adds the extension to its persisted remainder. No other clock or offset is introduced, so reboot, wake and wall-clock correction resolve an extended interval exactly as any other (ADR 0005).
- **Planned length.** `duration` grows by the same amount. History records the interval's plan as it stood when it ended, so `planned_seconds` includes the extension and `active_seconds` still comes from the timer's own remaining time (ADR 0007). Elapsed extended intervals record their full extended length as active time. The row does not keep the original plan; there is no schema change.
- **Scope.** Pomodoro `cycleLengths` are untouched, so the next interval, automatic or manual, starts at its normal length. Restarting an extended interval (Restart phase) restarts at its extended length, because the extension is part of that interval's plan.
- **Identity.** The session UUID is unchanged. The single per-session notification identifier `eave.focus.<session>` stays the same, and the notification plan's new delay makes `FocusNotifications` replace the pending request rather than add another. Automatic successors keep their derived identities (ADR 0005) and shift by the same amount. The expiry alarm, display clock and nudge coordinator already re-arm on any timer change.
- **Limits.** Offered lengths are 1, 5 (default) and 10 minutes. An interval can grow to at most 180 minutes, the longest custom timer and the snapshot validator's bound. Extension is refused while idle or completed, and an interval whose deadline has already passed completes rather than reopening.
- **Surfaces.** `ProductivityModel.extendFocus(by:)` commits through the same serialized `applyChange` as every other transition. The Focus page shows **+5 min** with a menu of other lengths, the compact Session menu has an Add time section, the command bar has **Add 5 Minutes**, and the Focus menu has **Add 5 Minutes** at ⇧⌘=. ⇧⌘= is unused elsewhere in the app menus and window shortcuts.

### Session intent

The idle Focus page offers an optional one-line "What are you working on?" field for Focus and Pomodoro. It is stored as the timer's existing `objective` (trimmed, at most 160 characters), which history already captures as `title` on focus intervals. It is shown under the readout while running.

## Alternatives considered

- **Start a new linked interval for the extra time.** Rejected: two rows and two notifications for one sitting, and it breaks Pomodoro round accounting.
- **Keep the original plan and store the extension separately.** Rejected for now: it needs a schema change for history, and the extended plan is what the user actually committed to. A later analytics release can add an optional field if it needs the distinction.
- **Allow extending a completed interval ("snooze").** Rejected: the completed interval is already recorded in history, so reopening it would rewrite a committed row or double-count.
- **A new session UUID on extension.** Rejected: it would orphan the pending notification and record the interval as interrupted.

## Consequences

The snapshot format is unchanged, so older snapshots decode and earlier builds can read snapshots that contain an extended timer. Focus history can't tell an extended interval from one planned at that length.
