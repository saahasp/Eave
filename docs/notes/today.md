# Today: morning glance (stream notes)

A presentation pass on Today, built on the 2.3.1 base (`ba451ea`). It changes no providers, sync semantics, schema, entitlements, permissions or dependencies. Nothing new is written to Google or Canvas. The ADR 0009 baseline, the Canvas 48-hour overdue window, `DueWork.group` and the `UpNext.rank` order are unchanged. The 2.3.1 Schedule timeline is untouched.

## What changed

### Week strip

A row of seven day cells sits under the header, starting today. It is computed by `WeekLoad` in the domain.

- Each cell shows the weekday (or "Today"), the date and the number of deadlines that fall on that civil day. Empty days show "–".
- An **overdue** cell comes first when anything is overdue.
- It counts exactly what Due Soon shows, so Past and baseline-resolved Canvas items don't count.
- Count chips are tinted by urgency: today is orange, tomorrow or a day with three or more deadlines is yellow, and later days use the accent. The overdue cell is red. The number is always shown, so color is never the only signal. Today's cell has an accent outline.
- Clicking a cell filters Due Soon to that day (`DueSoonFilter`) and scrolls Due Soon into view. Clicking it again, or **Show All**, clears the filter. A filter left over from a previous day clears at midnight.
- The strip is display only and hidden on first run.
- It covers 7 days, today through today + 6. Due Soon's window (ADR 0009) runs through today + 7, so an item due on the eighth day appears in Due Soon under Later but not on the strip.

### Due Soon

- **Sections:** Overdue, Today, Tomorrow, This week and Later, each with a count (`DueSoonSection`). These refine `DueWork.Group` without changing which items it holds. The 7-day window splits at the end of the calendar week: "This week" runs to the locale's week boundary, and the rest of the window is "Later". Past stays collapsed below.
- **Precise relative times** (`DueWork.preciseRelative` / `duePhrase`):
  - Timed deadlines: "Due in 45 min", "Due in 2 h 20 min" (under 3 h), "Due in 5 h" (under 12 h), "Due today 11:59 PM", "Due tomorrow 11:59 PM", "Due Tuesday 9:00 AM", "Due Jan 25, 11:59 PM", or "Due 3 h ago".
  - Date-only deadlines: "Due today", "Due tomorrow", "Due Tuesday", "Due Jan 25", "Due yesterday" or "Due 3 days ago".
  - Times round down, so the time left is never overstated.
  - Google Tasks and Canvas rows use these strings. Reminders keep their own due text.
- **Plan Study Time** hands the item's title to the existing Calendar study-planning flow (`WorkspaceView.planTask`, which suggests a fresh study gap). Canvas rows now have it as a hover action, in the context menu and in the accessibility actions. On Google Tasks rows, the existing "Schedule Study Block" action is renamed **Plan Study Time** everywhere, including the Tasks inspector.
- Mark Done, Open in Canvas and Start Focus are unchanged.
- The header shows the total count.

### Keyboard (Due Soon list focused)

| Key | Action |
| --- | --- |
| ↑ / ↓ | Move the selection (it scrolls into view) |
| Return | Open: task in Tasks, Canvas item in Canvas (or Calendar without a link), reminder editor |
| Space | Start Focus on a task or Canvas item |
| P | Plan Study Time |
| ⌘D | Mark Done or Complete, where allowed |
| Escape | Clear the selection |

The list is a single focus target: Tab to it, or click its empty space. When it gains focus, the first row is selected. When a row is completed, the selection moves to its neighbor. Every key except ⌘D is a plain key handled by the focused list, so none of them reach other pages, the sidebar or text fields. ⌘D is a hidden key-equivalent button that exists only while the list has focus and a row is selected.

`TodayKeyCommand` holds the table. A test checks it against `CalendarKeyCommand.reserved` (workspace ⌘1–⌘6, Focus, capture, Refresh, the command bar and standard menus) and the Calendar bindings. ⌘D conflicts with none of them, and ⌃⌘D (Look Up) stays reserved. Completing a task still goes through the queued, reviewed Google write path, with its usual permission checks (`GoogleWrites.canComplete` / `complete`, shared with Up next).

### Up next

The row explains why its item was chosen, using `UpNext.reason`, which reads the ranking rules without changing them:

- "Due in 5 h · Canvas" for the soonest deadline
- "Overdue · Due yesterday · Google Tasks"
- "Study plan 2:00 PM–3:00 PM · Due tomorrow · Google Tasks"

A help tag and an accessibility hint state the rule, for example "Picked because overdue work comes first". The header is now just "Up next", because the reason line names the study plan. The context menu gains **Plan Study Time** for Canvas items.

### Empty, loading and stale states

`TodayGlance` defines these states:

- **First run** (no Google Tasks, Canvas or Reminders connected): "Connect your work" with **Open Settings**.
- **Loading:** a small spinner and "Loading due items".
- **All caught up:** "All caught up · Nothing due in the next week" with **Open Calendar**.
- **Stale:** Google Tasks are stale after an hour without a sync, and Canvas after two missed refreshes. A line reads "Due items last updated 2 hours ago" with **Refresh**. If Due Soon is also empty, the empty state reads "Nothing due, as of the last update" with **Refresh**. Canvas's own status line still reports feed failures, and the stale line replaces its stale-only message.
- **Filtered and empty:** for example "Nothing due Friday", with **Show All**.

The notch's `DueSoonEmptyState.message` is unchanged.

## Files

- `Sources/EaveDomain/DeadlinePresentation.swift`: `DueSoonSection`, `DueWork.dayOffset`, `preciseRelative`, `duePhrase`, `WeekLoad`, `DueSoonFilter`, `UpNext.Reason`, `explanation`, `TodayGlance` and `TodayKeyCommand`
- `Sources/Eave/TodayView.swift`: the week strip, filter state, scroll reader and Up next reason. The Schedule is unchanged.
- `Sources/Eave/ProductViews.swift`: `TodayDueWork` (sections, filter, keyboard, empty and stale states), `GoogleWrites.canComplete` / `complete` and `DueSoonEmptyState.loading` / `hasSources`
- Hub edits:
  - `Sources/Eave/CanvasViews.swift`: `CanvasDueRow` gains an optional `planStudy` action and uses `duePhrase`
  - `Sources/Eave/GoogleViews.swift`: the compact task row uses `duePhrase`, and "Schedule Study Block" is renamed "Plan Study Time"
- `Tests/EavePhaseZeroTests/TodayGlanceTests.swift`: 11 tests

## Tests

`./scripts/test.sh` passed 195 tests in 13 suites: the 184 existing tests and 11 new ones. The new tests cover:

- strip bucketing by civil day
- heavy days
- the DST spring-forward and fall-back transitions
- the year boundary
- filters
- the week-boundary split for Sunday-first and Monday-first weeks
- grouping
- relative strings
- Up next reasons
- empty and stale states
- the key table

They use America/New_York, `en_US` and synthetic data.

`./scripts/build.sh` succeeded with no warnings.

## Manual checks outstanding

- **Keyboard:** Tab reaches the Due Soon list. The arrow keys, Return, Space, P, ⌘D and Escape behave as listed, only while the list has focus. ⌘D doesn't fire from other pages or text fields. Rename fields in task rows keep their keys. Also check whether the list joins the Tab loop with **Keyboard navigation** turned off in System Settings.
- **VoiceOver:** strip cells read, for example, "Today, Friday, January 15, 2 due, selected". The Up next hint reads the reason. Empty-state actions are reachable.
- **Reduce Motion:** filter changes and selection scrolling don't animate.
- **Increase Contrast:** strip tints and the selection outline stay legible.
- **Narrow window:** the strip's seven cells fit at the minimum width, with labels scaling down.
- **Visual review:** the strip spacing under the header, and the stale line copy.
