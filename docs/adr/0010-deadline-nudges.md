# 0010 · Deadline nudges

Accepted December 14, 2026. Extends [0002](0002-live-timer-completion-delivery.md) and [0005](0005-daily-focus-and-sizing.md) for notification ownership, [0007](0007-focus-history.md) for focus history queries, and amends [0008](0008-canvas-calendar-feed.md) for Canvas links, the course ID and schema v5.

## Context

Eave only helps when it is open, and it's easy to forget it exists. 2.3 lets it speak up about deadlines at useful moments without becoming noise. Notifications must arrive while Eave is in the background, asleep or quit. That means local `UNUserNotificationCenter` requests scheduled in advance, sharing the 64-pending-request system limit with the focus alerts from ADR 0002 and ADR 0005.

## Decision

### Kinds

Each kind can be turned on or off. Defaults are in parentheses.

1. **Deadline heads-up (on).** One notification at the lead time before each open deadline (default 24 h). Inputs are Google Tasks in readable lists that are open and not pending completion, plus Canvas assignments that are not Done, resolved by the baseline or Past (ADR 0009). A date-only task's deadline moment is the end of its civil day. The text names the deadline relative to the fire time ("due tomorrow", "due today at 11:59 PM"), with no time for a date-only task. It adds "No focus logged yet" when focus history has nothing for the item.
2. **Final reminder (off).** A second notification 3 h before a *timed* deadline. It's scheduled only while the item is open and cancelled at completion.
3. **Morning summary (on).** One notification at the morning time (default 8:30 AM). It's sent only when something is due in the next 48 h or a timed event starts before noon, for example "3 due in the next 2 days · first event 10:00 AM · 4 h free for study". The free time appears only when calendar coverage is complete. Only the next occurrence is scheduled, and it is rebuilt on every reconcile.
4. **Study-gap suggestion.** The notch is on by default and the notification is off. In study hours, once an open window of at least 30 minutes has started and something open is due within 72 h, the expanded notch Focus module shows "Up next: item · due when" with **Start focus** while idle. It never expands the notch or takes focus. The optional notification fires at the start of each later window today.

### Scheduling

- `NudgePlanner` in `EaveDomain` is a pure function of injected inputs. The inputs are the clock and calendar, candidates, settings, study hours, morning agenda, focus state, the delivered log and the focus-alert reservation. It returns the complete desired set within a **7-day horizon**.
- The platform `NudgeScheduler` diffs that set against pending requests through an injected `NotificationCenterScheduling` protocol. It adds or replaces only the changes and removes stale `eave.nudge.` requests. It never touches `eave.focus.` requests.
- **Budget:** nudges use at most 64 − max(24, pending non-nudge requests + 4) slots, soonest first. 24 covers the longest Pomodoro chain (12 rounds of focus and break), so focus alerts always fit and keep priority.
- **Reconciling:** the app reconciles, debounced by about 1.5 s, whenever any input changes:
  - a Google or Canvas refresh
  - Done or completion queued
  - a settings change
  - a timer phase change
  - activation or wake
  - the next day boundary or morning time

### Identity and dedupe

- **Identifiers:** a request identifier is `eave.nudge.<kind>.<hash>`. The hash is a SHA-256 prefix of the kind, source, connection, item ID, deadline value and lead minutes.
  - A changed deadline or lead produces a new identity, and the old request is cancelled as stale.
  - Completion, Done, Past or resolved status, or lost read access removes the candidate, so its request is cancelled.
  - A coalesced notification hashes its sorted member identities. A morning summary hashes its day.
- **Bookkeeping:** delivered and scheduled state lives in SQLite (schema v5), in a `nudge_log` table, not in the snapshot.
  - The log changes with every reconcile and grows with each delivery. Keeping it in the snapshot would churn the snapshot's concurrent-write comparison and its size, for the same reasons as ADR 0007.
  - Each row stores the identifier, kind, fire time, state (`scheduled`, `delivered` or `cancelled`), the delivery time, the item references as JSON (source, connection and item ID), and an optional group identifier.
  - A coalesced heads-up also writes a row for each member identity, pointing at the group. Once the group is delivered its members count as covered, so none of them returns as a late nudge, but only the group counts toward the daily cap.
  - A `scheduled` row whose fire time has passed and whose request is no longer pending counts as **delivered**: Notification Center delivers due requests on wake and after quit. A foreground presentation also records it immediately.
  - Rows older than 14 days are pruned.
  - An identity is delivered at most once, across relaunch and reboot.

### Caps, quiet hours and coalescing

The planner applies these steps in order:

1. **Lateness rule.** A nudge whose ideal fire time has passed without delivery fires now only while it is still useful:
   - heads-up: the deadline is at least 1 h away
   - final reminder: the deadline is at least 30 minutes away
   - morning summary: no more than 60 minutes late

   Otherwise it's dropped. Eave never replays a backlog after relaunch.
2. **Pause.** **Pause nudges for today** holds everything due to fire on the current civil day. Heads-ups and final reminders move to the next day: midnight falls in quiet hours, and because the earlier time is inside the pause, step 3 waits for quiet hours to end. They're dropped if the deadline comes first. Today's morning summary and study-gap notifications are dropped. The pause ends by itself at midnight.
3. **Quiet hours.** The default is outside study hours; a custom window is optional. A heads-up or final reminder that lands in quiet hours moves **earlier**, to 30 minutes before that quiet period began on the preceding active day. For example, an 11:59 PM Tuesday deadline with a 24 h lead fires at 9:30 PM Monday, and a date-only task due Tuesday (deadline midnight) does the same. Only when that earlier time has already passed, or falls inside a pause or running focus, does the nudge wait for quiet hours to end instead, and it's dropped if its deadline comes first. Morning summaries and study-gap notifications in quiet hours are dropped. (Amended in review: the first 2.3 build always waited for quiet hours to end, which moved most 11:59 PM heads-ups to the morning of the due day.)
4. **Focus.** Nothing fires while a focus interval is running. Nudges in the remaining interval move to its end, which is the next break or the end of the session. They're dropped if the deadline comes first. Later focus intervals are handled when they start, because a timer change reconciles.
5. **Coalescing.** Heads-ups firing within the same 15 minutes become one notification at the earliest time, for example "3 assignments due tomorrow".
6. **Daily cap.** At most 4 nudges per civil day by default, configurable, counting deliveries already logged that day and the morning summary. The earliest win, and the rest are dropped. A dropped heads-up may return as a late nudge on a later reconcile if it is still useful.

### Content and privacy

`architecture.md` asks that rich provider content stays out of previews by default. Eave shows titles because the nudge is useless without them, and relies on three layers:

- macOS **Show Previews** (for example "When Unlocked"). Each category sets a generic hidden-preview placeholder.
- A Eave setting, **Show titles in notifications** (default on). When it's off, the text is generic: "A Canvas assignment is due tomorrow at 11:59 PM." with no title or course.
- Content never contains URLs, Canvas or Google IDs, notes or account emails. Titles are stripped of URL-, email- and feed-token-shaped text. `userInfo` holds only the nudge identifier, and the app resolves the item from `nudge_log` and live data.

### Actions and permissions

- **Start focus** brings Eave forward and starts linked focus through the serialized model.
- **Open** opens the task or the Canvas assignment.
- **Mark Done** is offered only for single Canvas items and is local.

No action writes to a provider: Google completion stays in the app. Nudges reuse the existing notification authorization. If it's denied, Settings says so, and the notch suggestion still works. There are no time-sensitive or critical notifications and no new entitlement.

### Canvas links, course ID and schema v5 (amends 0008)

- **Direct links.** Canvas builds each feed `URL` as `https://<context host>/calendar?include_contexts=course_<N>&month=…&year=…#<fragment>`. The fragment is `assignment_<id>` for assignments, and `assignment_<parent id>` for discussion sub-assignments (`CalendarEvent::IcalEvent#to_ics`). **Open in Canvas** therefore opens `https://<connected host>/courses/<N>/assignments/<M>`, which Canvas redirects to the discussion for a checkpoint. Calendar events and any link that can't be mapped fall back to the feed link.
- **Course ID.** The numeric course ID from `include_contexts` is stored on each item. The cache record version is 2: a version-1 cache is ignored and reseeded on the next refresh, so Eave shows no Canvas deadlines while offline right after the upgrade.
- **Schema v5** adds the following. The migration is transactional, idempotent and fails closed on newer versions.
  - a nullable `canvas_course_id` column on `focus_intervals`
  - an index on that column
  - the `nudge_log` table
- **Backfill.** Existing Canvas-linked rows are backfilled best-effort after each successful feed refresh, from that feed's code-to-ID mapping. Only rows with a null ID and a matching connection are filled, and codes that map to more than one ID are skipped. Unknown rows stay null.
- **Display keys.** Course names and colors key on the course ID and fall back to the code. That moves some 2.2.1 colors once.

### Focus history

A focus-logged query checks whether any focus has been recorded for a Canvas item (connection and UID) or a Google task (connection, list and task), and returns the logged sets in one read for the planner. A course-ID query complements the code query.

## Alternatives and consequences

- **A background timer that posts notifications on demand.** It fails after quit and sleep. Pre-scheduled requests survive both, at the cost of reconciling.
- **Repeating calendar triggers for the summary.** Their content would be stale, so only the next one is scheduled.
- **Bookkeeping in the snapshot.** Simpler, but it churns the concurrent-write comparison (see above).
- **Delivery detection.** Notification Center can't distinguish delivered from dismissed after the fact. "Fire time passed and no longer pending" is the conservative signal, and it never double-delivers.
- **Late heads-ups.** Dropping a stale heads-up means the user can miss it if the Mac was off past the lead time. The Today and notch counts still show the deadline.
