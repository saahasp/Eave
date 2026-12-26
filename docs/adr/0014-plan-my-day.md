# 0014 · Plan My Day

Accepted December 23, 2026. Extends [0006](0006-daily-intelligence.md) for study plan references and [0009](0009-deadline-presentation-and-today-focus.md) for the Up next ranking.

## Context

Today already finds open study windows and Up next already ranks open work, but turning them into a plan is manual: one block at a time, and only for Google Tasks. Plan Study Time on a Canvas assignment passes a title to the Calendar page, because a plan block can only reference a Google task. For students, most real work is Canvas assignments. Eave should propose how to spend today's free time, show whether the week's work fits the week's free time, and nudge toward work that hasn't been started.

## Decision

### Ownership (unchanged)

- Study plans stay local to the Mac, in the productivity snapshot (ADR 0006). Nothing is written to Google Calendar, Google Tasks or Canvas.
- A plan block may now reference a Canvas item. The reference is a read-only pointer (connection and UID). Canvas remains strictly read-only.
- Proposals are computed on demand and never stored until the person accepts them. Accepting saves through the existing `ProductivityModel.editDailyPlan` path, and every block is revalidated with `DailyPlan.schedule` against fresh availability at save time.

### Plan references

`DailyPlan.TaskReference` gains a Canvas case. It keeps `connection` and holds either a Google task link or a Canvas UID with an optional course ID.

- **Encoding.** A Google reference encodes exactly as before (`connection` and `link`), so older builds still read Google blocks. A Canvas reference encodes `connection` and `canvas: { uid, courseID? }`.
- **Decoding.** `link` decodes as Google, otherwise `canvas` decodes as Canvas. Saved 2.4 plans decode unchanged. The snapshot is a JSON payload, so this needs **no schema change** (still v5).
- **Identity.** A Canvas reference is equal by connection and UID. The course ID is display metadata and is ignored for equality, so a backfilled course ID doesn't orphan a block.
- **Downgrade.** A 2.4 build can't decode a snapshot that contains a Canvas reference and would report a storage error. Downgrades are not supported; this is recorded as a consequence.

### StudyPlanner

`StudyPlanner.propose` in `EaveDomain` is a pure function of injected inputs: the clock, the calendar, study hours, whether calendar availability is complete, busy intervals, existing plan blocks, and ranked items with their deadlines, estimates and logged focus.

- **No coverage, no plan.** With incomplete or stale calendar coverage it proposes nothing.
- **Windows.** Free time is the study-hours window from now (rounded up to the minute) minus busy events and existing blocks, the same rule as Today's study windows.
- **Order.** Items are taken in Up next order and each gets the earliest time that fits, so the most urgent work comes first.
- **Blocks.** At least 25 minutes and at most 90 minutes, in 5-minute steps, with a 10-minute break after each proposed block. A block never overlaps an event or an existing block, never ends after the item's deadline moment, and never leaves study hours.
- **Overdue work.** Amended at integration: an item whose deadline has passed is planned with no cutoff, because late work is still the most useful thing to schedule. It leads Up next too.
- **Splitting and rounding.** Sessions start on a 5-minute mark. An item takes the earliest window that fits its whole remaining estimate (up to 90 minutes) before it is split across smaller windows, and a leftover under 25 minutes gets no further session.
- **Remaining work.** The estimate minus focus already logged on the item, minus minutes already planned for it today. Started work keeps at least one 25-minute block. An item fully covered by existing blocks gets none.
- **Reason.** Each proposal carries one line, for example "Due tomorrow 11:59 PM · No focus yet · About 2 h of work".

### Estimates

`StudyEstimate` derives effort from focus history (ADR 0007): for a Canvas course, the average total focus per item linked to that course (keyed like `FocusCourseTotal`, course ID first), clamped to 25 minutes–4 hours and rounded to 5 minutes. Without course history, or for a Google task, the estimate is 60 minutes. Estimates are always labeled approximate in the interface.

### Workload outlook

`WorkloadOutlook` compares estimated work due with free study time for each of the seven days of Today's week strip.

- Work is the remaining estimate of each open item, on the civil day it's due. Overdue and Past items are excluded.
- Free time is study hours minus busy calendar events, from now for today. Planned study blocks are **not** subtracted, because they are time spent on the same work.
- A day's free time is shown only when that day's calendar availability is complete. Otherwise Eave shows no number rather than a wrong one.
- When cumulative work due by a day exceeds cumulative free time through that day by at least 15 minutes, and every day through it has complete coverage, Today shows one line for the earliest such day: "About 9 h of work due by Thu, 5 h free — start today."

### Ranking: "No focus yet" (amends 0009)

`UpNext.rank` gains an escalation, applied when the caller supplies `now` and a candidate's `focusLogged` flag:

- A candidate with no logged focus whose deadline moment is within 72 hours (or already past) ranks above the other candidates due on the **same civil day**: those already started, and those whose focus is unknown. Overdue still comes first, and an earlier day still beats a later one. The order is lexicographic on (overdue, civil day, escalated, the 2.4 due-work order), so it stays a strict weak order.
- Up next's explanation adds "No focus yet" for such a candidate.
- Candidates with an unknown flag (nil), or a call without `now`, rank exactly as in 2.4.

The rule lives in the shared ranking, so Up next, the notch suggestion, nudges and the Next Deadline intent agree once each caller supplies the flag and the clock. In 2.5, Today, the notch suggestion and the Next Deadline intent all supply both. The notch and the intent read the model's cached focus-logged set, which refreshes when history changes. Deadline nudge content already says "No focus logged yet" (ADR 0010) and doesn't depend on the order.

### Smart focus length

Up next's **Start focus** on a Google task proposes a length that ends before the next timed event today: the time until that event rounded down to 5 minutes, capped by the Settings focus length, and at least 15 minutes. With no event before the Settings length ends, or less than 15 minutes free, it uses the Settings length. The button says so: "45 min fits before 3:00 PM Lecture". A planned block keeps its own remaining length. Canvas focus keeps the Settings length until the model has a Canvas start with a custom length.

## Alternatives and consequences

- **Writing proposals to Google Calendar.** Rejected by ADR 0006: plans stay local and work offline.
- **A separate plan table in SQLite.** The snapshot already owns plans with transactional saves and validation; a table would duplicate that and need a v6 migration.
- **Per-item effort fields.** Neither Google Tasks nor the Canvas feed carries effort. History-based averages are honest and need no input, at the cost of being rough early in a term.
- **Escalating every unstarted item within 72 hours above everything started.** That could rank an unstarted item due in three days above a started one due in two hours. Limiting it to the same civil day keeps the deadline order.
- **Subtracting planned blocks from outlook free time.** That would count planned work twice.
- Canvas blocks appear on Today's schedule and the Calendar page with the item's title, resolved through the Canvas snapshot. A block whose item has left the feed shows "Planned task unavailable".
