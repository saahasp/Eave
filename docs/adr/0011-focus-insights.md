# 0011 · Focus insights

Accepted December 18, 2026. Builds on [0007](0007-focus-history.md) for focus history and [0010](0010-deadline-nudges.md) for course identity.

## Context

Eave has recorded every finished focus and break interval since 2.1.1, and Canvas links since 2.2. Weeks of real history now exist, but the only view of it is today's total on Today and the Focus page. The product owner asked for one thing: **weekly focus time per course and per task**. Heatmaps and other dense visualizations were explicitly ruled out.

## Decision

### Placement

An **Insights** section sits on the Focus page below today's total. It is not a new sidebar page, Settings pane or window. It has week navigation (‹ This week ›, up to 104 weeks back, never forward of the current week), the week's total with the change against the previous week, a Swift Charts bar chart of the days, a streak, the daily goal with today's progress, session statistics, and ranked **By course** and **By task** lists. With no history at all it shows a short empty state.

### Computation

`FocusAnalytics` in `EaveDomain` is a pure function of the entries, the injected `Calendar` (time zone and first weekday) and "now".

- **Week:** `Calendar.dateInterval(of: .weekOfYear:)`, so it follows the calendar's first weekday. Days are civil days walked with `dateInterval(of: .day:)`, so DST weeks have one 23- or 25-hour day and always seven bars.
- **Day membership:** an interval belongs to the civil day in which it ended (ADR 0007). Neither the start time nor a null `started_at` affects any total. An interval that crosses midnight counts entirely on its end day.
- **Sessions:** focus-kind intervals with active time above zero. Breaks are totalled separately and never count as focus or toward a streak.
- **Completion rate:** sessions that ended `elapsed`, out of all sessions. The other reasons (`manual`, `skipped`, `interrupted`) are exposed as counts.
- **Courses:** Canvas-linked focus grouped by `CanvasCourse.key` (course ID when known, otherwise the code; ADR 0010), so the chip and color match every other surface. A Canvas item with neither groups as "Canvas".
- **Tasks:** grouped by reference: a Google task by connection, list and task ID, or a Canvas item by connection and UID. The title shown is the most recent non-empty title captured at session start, so a renamed, completed or deleted task stays readable. Focus with no link is reported as one "not linked to a task" total, not grouped by typed objective.
- **Recovered intervals:** included in every total, as ADR 0007 records them from committed deadlines. The week's recovered session count is exposed and shown as a footnote.
- **Comparison:** for a week in progress, against the previous week up to the same weekday and wall-clock time, so Wednesday afternoon isn't compared with a full week. The cutoff is built from the day offset and time of day, not elapsed seconds, so a DST change in either week doesn't move it. A past week compares with the whole previous week.
- **Streak:** consecutive civil days, ending today, with focus at or above the daily goal, or at least one minute without a goal. If today hasn't reached the threshold yet, the streak counts through yesterday and says "focus today to continue", because today is still in progress. The read window is 366 days. A streak that reaches it shows as "N+".

### Daily goal

The goal is a local preference (`UserDefaults` key `focus.insights.daily-goal-minutes`, 0 for none) chosen from a menu in the section: none, or 30 minutes to 6 hours. It isn't in the snapshot, isn't synced and isn't in Settings. The chart draws it as a dashed rule. `ProductivityModel.todayFocusGoalProgress` exposes today's progress from the existing `focusToday` summary so other surfaces can show it later.

### Storage

No schema change. The section reads the existing day-range query, `focusHistory(endingIn:)`, twice: the previous and displayed weeks (14 days) and the streak window (366 days, backed by the `ended_at` index). `ProductivityModel.loadFocusHistory(endingIn:)` forwards to the storage actor. The section reloads when the week, the goal, today's summary or the history count changes, so a finished session or a deleted history updates it. Nothing runs or animates while idle.

## Alternatives and consequences

- **A separate Insights page:** rejected for now. The data belongs to focus, and one more sidebar item costs more than a section.
- **Heatmaps or a calendar grid:** ruled out by the product owner.
- **SQL aggregation (`GROUP BY` per day and course):** rejected. Civil days depend on the time zone and DST, which SQLite doesn't know, and a year of intervals is small enough to aggregate in memory. It can be revisited if profiling shows a cost.
- **Splitting intervals across midnight by `started_at`:** rejected. It contradicts ADR 0007's day rule, used by Today's total, and pre-2.1.1 rows have no start.
- **Storing the goal in the snapshot:** deferred. It would sync with nothing, and a preference avoids a snapshot field. If nudges or the notch start using the goal, moving it into `FocusSettings` is a decoder-compatible change.
- **Comparing against the full previous week while in progress:** rejected, because the delta would read as a deficit until Sunday.
