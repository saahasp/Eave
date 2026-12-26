# Eave 2.4 · Focus Insights

Eave 2.4 delivers the planned focus analytics, and also polishes every surface used daily: Focus, Today, the menu bar, the notch, Settings, Tasks and Canvas. It also adds Shortcuts, Spotlight and Siri actions. It changes no provider ownership, sync semantics or schema (still v5), and adds no dependencies, entitlements or permissions. Detailed records for each workstream are in [docs/notes](notes/).

## What's new

### Focus Insights ([ADR 0011](adr/0011-focus-insights.md))

The Focus page gains an **Insights** section, built on the focus history recorded since 2.1.1:

- **Week view:** navigate with ‹ This week ›. It shows the total and the change since the same point last week, plus a bar chart by day.
- **Daily goal:** an optional goal, drawn as a dashed line, with today's progress and a streak of days at the goal.
- **Ranked lists:** By course, with course chips, and By task.
- **Session stats:** the session count, completion rate, longest session, break time, and a note when recovered sessions are included.

The week follows the calendar's first weekday, and an interval counts on the day it ended. The goal is a local preference. There are no heatmaps.

### Focus timer ([ADR 0012](adr/0012-session-extension.md))

- **Extending a session:** **+5 min** (1, 5 or 10 from its menu) works on a running or paused interval, up to 180 minutes. It's available on the Focus page, the Focus menu (⇧⌘=), the command bar, the menu bar, the notch and Shortcuts.
  - The persisted end time stays the time authority.
  - The notification moves to the new end time and keeps its single identifier.
  - History records the extended plan.
- **Session intent:** an optional "What are you working on?" field. It's stored as the session objective, so history keeps it.
- **Readout:**
  - a progress ring that ticks at most once a second and only while visible
  - "Ends at 3:45 PM"
  - Pomodoro round dots
- **Focus page shortcuts:** ⇧⌘→ for Skip and ⌘. for Stop.

### Today

- **Week load strip:** seven days of deadline counts, colored by urgency. Click a day to filter Due Soon.
- **Due Soon sections:** Overdue, Today, Tomorrow, This week and Later, with counts and precise relative times ("Due in 2 h 20 min", "Due tomorrow 11:59 PM").
- **Plan Study Time** is on Canvas and Google Tasks rows.
- **Up next** explains its pick ("Due in 5 h · Canvas"). The ranking is unchanged.
- **Keyboard:** ↑/↓, Return, Space (focus), P (plan) and ⌘D (Done, where allowed) while the Due Soon list has focus.
- **Empty states:** first-run, loading, all caught up, and stale data each offer one action.

### Menu bar

The menu bar window is a mini-dashboard:

- **Focus card:** the phase, digits, a progress bar, the end time, Pause/Resume (⌘↩), +5 min, Stop (⌘.) and the presets.
- **Next up:** the event in progress or the next event.
- **Due soon:** the next three deadlines, each with a course chip.
- **Today line:** today's focus total.
- **Footer:** Open Eave, Go to, Command Bar, Settings and Quit.

An optional icon badge for deadlines due within 3 hours is off by default.

### Notch

- **Closed tab:** a thin phase-colored progress line under the digits. When idle, an optional "2 due" signal for work due within 24 hours (Settings → Notch).
- **Focus module:** the phase, end time, round dots, Pause/Resume, +5 min and Stop.
- **Tasks:** grouped into Overdue / Today / Tomorrow / This week, with chips.
- **Calendar:** a "Next" summary with Join for meeting links.
- **Mirror:**
  - Fill/Fit, Mirror and a "Camera on" indicator
  - an explicit Turn On/Turn Off
  - capture now stops when Eave resigns active
  - device discovery moved off the main thread

### Settings, Tasks and Canvas

- **Settings:** every tab is a grouped form with section footers. Each account has one status row with its health, last sync and one primary action.
- **Reset to Defaults** for Focus and for Notifications preferences, each with a confirmation. Neither touches history or accounts.
- **Tasks:**
  - adopts the design system
  - pending and conflict states use words and symbols
  - ⌘F search across titles, notes and list names
  - a full keyboard path that keeps the existing approval rules
- **Canvas:**
  - recovery messages for feed errors
  - an inline "New Calendar Feed URL" for expired feeds
  - a course list with colors, upcoming counts and inline name overrides

### Shortcuts, Spotlight and Siri ([ADR 0013](adr/0013-app-intents.md))

The actions are:

- Start Focus (optional minutes)
- Start Pomodoro
- Pause or Resume
- Stop
- Add 5 Minutes
- Next Deadline
- Today's Focus
- Open Today
- Open Calendar

Timer actions run in the background through the same serialized model path as every other surface. Read-only answers use loaded state and never use the network. Only Xcode-built apps contain the App Intents metadata.

## Verification

| Check | Result |
| --- | --- |
| `./scripts/test.sh` | 254 tests in 19 suites passed: 184 from 2.3.1 and 70 new |
| `./scripts/build-development.sh Release` | Succeeded with no warnings. 2.4.0 (9), strict signature verification passed, and `Metadata.appintents` is in the bundle |
| Independent review | Two read-only reviews of the integrated diff: logic, then UI and accessibility. Fixed findings: Due Soon keys could be captured during an inline Rename, Open Today did nothing when the Today window was closed at quit, the Add 5 Minutes reply near the 180-minute limit, Insights not rolling over at midnight, a hung loading state on read errors, a color-only overdue signal in the notch, a duplicated Complete rule in the notch, VoiceOver grouping that hid buttons, and design-token adoption |
| Install the signed build | Installed 2.4.0 (9) on December 18, 2026 after a graceful quit. The executable hash matches the build, strict verification passed, the expected bundle identifier and team, and the app relaunched |

## Decisions

- **Week strip window:** the week strip shows seven days. Items due on the eighth day of Due Soon's window appear only under Later.
- **Notch tab:** the "N due" signal is on by default, so the idle tab's task badge rarely shows. Turn it off in **Settings → Notch** to get the 2.0 badge back (amends the idle tab in [ADR 0004](adr/0004-notch-task-summary-and-capture.md)).
- **Notch Complete:** it now follows Today's rule, so a cached task with an unknown assignment state can't be completed from the notch.
- **Today Due Soon:** "Schedule Study Block" is renamed "Plan Study Time" everywhere.

## Manual checks

None of these has been performed. Each stream note lists its own in detail:

- [Focus Insights](notes/focus-insights.md): totals with real history, goal and streak, VoiceOver on the chart.
- [Timer](notes/timer-engine.md): ⇧⌘= on a physical keyboard, a single notification at the extended end, even after quitting.
- [Today](notes/today.md): Due Soon keyboard keys only while the list has focus, strip at the minimum width.
- [Menu bar](notes/menu-bar.md): icon and digits render together in the status item, badge timing.
- [Notch](notes/notch.md): progress line and "99+ due" at each scaling, camera stops when clicking another app, Join.
- [Settings and Tasks](notes/settings-tasks.md): the reset confirmations, Canvas feed replacement, Tasks keyboard path.
- [App Intents](notes/app-intents.md): actions appear in Shortcuts and Spotlight, background runs bring no window forward, Siri speech.
