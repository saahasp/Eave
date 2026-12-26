# Plan My Day (Eave 2.5, Stream A)

Decision record: [ADR 0014](../adr/0014-plan-my-day.md). No schema change (still v5), no new dependency, entitlement, permission or network use. Plans stay local, and Canvas stays read-only.

## What shipped

### Canvas assignments in study plans

- `DailyPlan.TaskReference` holds either a Google task link or a Canvas UID (with an optional course ID). Google references keep the 2.4 JSON encoding, so saved plans decode unchanged. Canvas references compare by connection and UID only.
- Today's schedule shows Canvas blocks with the assignment title, and their menu offers Open in Canvas, Start linked focus and Remove session.
- Up next's **Plan Study Time** opens the inline review scoped to that item when today has free windows, and falls back to the Calendar page otherwise. Due Soon rows still route to the Calendar page (their file belongs to another stream).

### StudyPlanner (`Sources/EaveDomain/StudyPlanner.swift`)

- `StudyPlanner.propose` takes items in Up next order and fills today's free time (study hours from now, minus busy events and existing blocks). Blocks are 25–90 minutes in 5-minute steps, with 10-minute breaks, and never end after the item's deadline. Overdue items get no proposal. At most eight proposals.
- It proposes nothing unless calendar availability is complete and fresh.
- Remaining work is the estimate minus logged focus, minus minutes already planned for the item today. Started work keeps one 25-minute block.
- `StudyEstimate` averages total focus per Canvas item in a course from the last 180 days of history (25 min–4 h), otherwise 60 minutes.

### Plan my day in Today

- A **Plan my day** row under Up next ("3 hr 20 min free for study today") appears when today has study windows.
- It opens an inline review with one checkbox per proposed session (time, length, title and reason, all included by default), **Add to plan** and **Cancel**. Escape cancels.
- Adding saves through `ProductivityModel.editDailyPlan` and revalidates each block with `DailyPlan.schedule` against fresh availability. A block that has already started is trimmed to start now. Today then says how many sessions were added, or why none fit. VoiceOver announces the proposal count and the result.

### Workload outlook

- With open work, each week strip day shows approximate work due over free study time, for example "2/5 h". Free time appears only for days with complete calendar availability, and work shows alone otherwise.
- When work due by a day exceeds free time through it by 15 minutes or more, one line appears under the strip: "About 9 h of work due by Fri, 6 h free — start today." Its tooltip and VoiceOver label say the estimates are approximate.

### "No focus yet" ranking

- `UpNext.rank(_:planned:zone:now:)` puts work due within 72 hours with no logged focus first within its civil day. Without `now`, or with unknown flags, the 2.4 order is unchanged.
- Today supplies both, and Up next's explanation reads, for example, "Due tomorrow 11:59 PM · No focus yet · Canvas".

### Smart focus length

For a Google task, Up next's button reads "Start 45 min focus" with "45 min fits before 3:00 PM Lecture" under the explanation. The length is capped by the Settings focus length, and is at least 15 minutes. A planned block keeps its remaining time. Canvas items use the same fitted length.

### Today hierarchy

- The greeting is a headline, and the date and briefing share one secondary line, so Up next's title is the largest text on the page.
- **Start focus** is the only prominent button. Open, Complete or Mark Done, and Plan Study Time moved into a trailing "More actions" menu, and remain in the context menu and accessibility actions.
- Today's open-task filter now uses `OpenWork.openTasks`.

## Tests

`Tests/EavePhaseZeroTests/PlanMyDayTests.swift`, 15 tests:

- decoding the 2.4 plan encoding
- the Canvas reference round trip and identity
- snapshot persistence without a schema change
- estimates
- proposal order, windows, breaks, caps, deadlines, existing blocks and logged focus
- study hours
- empty and incomplete-coverage cases
- DST (spring forward) and time-zone boundaries
- the workload outlook, including unknown days, tolerance and fall-back free time
- smart focus length
- the "No focus yet" ranking, including the notch suggestion using the shared rank
- the explanation text

The full suite has 269 tests in 20 suites, and all pass. `./scripts/build.sh` succeeds with no warnings.

## Integration (done in 2.5)

- The notch suggestion and the Next Deadline intent use the "No focus yet" order through the model's cached focus-logged set. Every surface counts only focus with active time, and matches task rows recorded without a connection by link.
- Canvas focus uses the fitted length through `startFocus(canvas:connection:minutes:)`, including a Canvas plan block's remaining time.
- The Calendar page resolves Canvas blocks, and Due Soon's Plan Study Time opens the scoped review.
- After the render-gallery review, sessions start on 5-minute marks, overdue work is planned with no cutoff, work that fits a later window whole isn't split, and a leftover under 25 minutes isn't given another session.

## Manual checks

None of these has been performed.

- **Plan my day flow.** With a fresh calendar, Plan my day proposes sensible sessions. Unchecking one updates "Add N to plan". Added sessions appear on Today's schedule. Google and Canvas sessions also appear on the Calendar page with their titles.
- **Keyboard.** Tab reaches Plan my day, each checkbox (with Keyboard navigation on in System Settings), Cancel and Add. Space toggles, and Escape cancels.
- **VoiceOver.**
  - The review announces "N study sessions proposed" and the result.
  - Each checkbox reads its title, time, length, Included or Not included, and its reason.
  - Strip cells speak "about 2 h of work due, 5 h free (estimate)".
  - The "More actions" menu is labeled with the task title.
- **Smart focus.** With an event 30–50 minutes away, Start focus on a Google task shows the fitted length, and the timer starts at that length.
- **Hierarchy.** At the minimum window width, Up next's title outranks the greeting, and the trailing menu doesn't wrap awkwardly.
- **Outlook.** The strip's "2 of 5 h" numbers look right against a known week. They disappear for days beyond the synced calendar range, and the shortfall line reads calmly.
- **Restart.** A Canvas plan block survives a relaunch.
