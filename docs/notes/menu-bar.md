# Menu bar mini-dashboard

Stream: menu-bar. Status: implemented and unit-tested; manual checks below are outstanding.

## What changed

The menu bar extra keeps `.menuBarExtraStyle(.window)` and becomes a glanceable mini-dashboard. `FocusStatusLabel` and `FocusMenuView` moved from `ProductViews.swift` to `Sources/Eave/MenuBarViews.swift`.

### Status item

- A stable `timer` icon. While a session runs or is paused and "Show remaining time in the menu bar" is on (and the notch isn't already showing the time), the digits render beside the icon as one monospaced string. Paused uses `pause.circle`. A completed session shows the completion symbol, as before.
- The label re-renders only when the model's display clock changes: at most once per second, and only while a timer runs. When idle, nothing ticks.
- Optional idle badge (Settings → "Badge the menu bar icon when a deadline is due within 3 hours", default off, `UserDefaults` key `menu-bar.deadline-badge`). It shows `N.circle.fill` beside the icon. It updates on an explicit `TimelineView` schedule at the instants the count changes (`MenuBarSummary.badgeChanges`), not on a timer. Date-only deadlines (all Google Tasks) count from three hours before the end of their day. Overdue, Past, baseline-resolved and done work never count.

### Window

1. **Focus card**, tinted in the phase color: phase and round, objective, digits (numeric transition, none under Reduce Motion), progress bar, "Ends 3:42 PM" or "Paused", the next phase, Pause/Resume (⌘Return), Stop (⌘.), and a Session menu (skip phase, restart cycle, restart phase). When idle it shows the default start (⌘Return), the presets and Pomodoro. Completed sessions reuse `FocusActions`.
2. **Next up**: the event in progress (from the 2.3.1 `ScheduleTimeline` current emphasis, with "ends in 20 m"), then the next timed calendar event from `TodaySchedule.next`, with "in 25 m", "at 7:30 PM", "tomorrow at 9:00 AM" or "Wed at 9:00 AM". It appears only when Google Calendar is connected. Clicking opens Calendar.
3. **Due soon**: the next three open deadlines from `OpenWork.entries` (Google Tasks plus Canvas, pending completions excluded), filtered to Due Soon groups and ranked by `UpNext.rank` (overdue first, then soonest). Each row has a course or task-list chip and `DueWork.relative`. Clicking opens Canvas items in Canvas (Today when the item has no link) and Google tasks in the Tasks page. The context menu and the accessibility actions add Start Focus. "All in Today" appears when more items exist. Apple Reminders aren't included, matching Up next and nudges.
4. **Today line**: "1 h 36 min focused today · 3 sessions" from `ProductivityModel.focusToday`, refreshed when the window opens.
5. **Footer**: Open Eave (⌘O), Go to (every workspace page), Command Bar… (shows the configured global shortcut), Settings… (⌘,), and Quit Eave (⌘Q).

The glance sections update once a minute, and only while the window is visible.

## Pure logic

`Sources/EaveDomain/MenuBarSummary.swift` holds the item selection (`dueSoon`, `dueSoonCandidates`), the badge (`dueWithin`, `badgeChanges`, `badgeDescription`) and strings (`endsDescription`, `endsIn`, `startsIn`, `focusLine`). It reuses `UpNext`, `DueWork` and `TodayBriefing.shortDuration` instead of re-deriving deadline rules. The tests are in `Tests/EavePhaseZeroTests/MenuBarSummaryTests.swift` and use America/New_York with synthetic items.

## Project file

`MenuBarViews.swift` is registered in `Eave.xcodeproj/project.pbxproj` (IDs `A24E1100000000000000000A` file reference and `…0B` build file). Domain files come from the package and need no entry.

## Hooks for other streams

- **+5 min**: a commented-out button in `MenuFocusCard.controls`, marked `TODO(menu-bar, extend-focus)`. Enable it once `ProductivityModel.extendFocus(by:)` lands, after confirming its unit and whether it applies while paused.
- `CanvasMenuDeadlines` in `CanvasViews.swift` is no longer used, because Due soon replaces it. Delete it during integration if no other stream adopted it.

## Manual checks

- The status item shows the icon and digits together, with no width jitter, at 00:09, 59:59 and 01:00:00. SwiftUI flattens `MenuBarExtra` labels, so confirm that both the image and the text render. If only the icon shows, fall back to the text-only label.
- The idle badge appears and clears at the expected times with the preference on, and nothing shows with it off.
- Keyboard: ⌘Return, ⌘., ⌘O, ⌘, and ⌘Q in the open window. Tab traversal with Keyboard navigation enabled. Escape closes the window.
- VoiceOver reads the status item, the focus card, each Due soon row (title, course, due time and hint) and the footer.
- Reduce Motion: no numeric digit transition.
- Opening a Canvas item launches the browser. Opening a Google task selects it in Tasks. Settings… brings the Settings window forward.
