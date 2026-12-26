# Eave 2.3 · Deadline nudges

Eave 2.3 speaks up about deadlines while it's in the background, asleep or quit, using local notifications scheduled in advance. It also suggests focus in the notch during open study time, opens Canvas assignments directly, and keys courses on their Canvas course ID. It adds schema v5 and no provider writes, OAuth changes, entitlements or permissions. See [ADR 0010](adr/0010-deadline-nudges.md).

## What changed

### Deadline nudges

Nudges cover open Google Tasks in readable lists and Canvas assignments that aren't Done, resolved by the baseline or Past.

| Kind | Default | What it says |
| --- | --- | --- |
| Heads-up | On, 24 h before | "Problem Set 3 · CS 210 is due tomorrow at 5:00 PM. No focus logged yet." |
| Final reminder | Off | The same, 3 h before a timed deadline |
| Morning summary | On, 8:30 AM | "3 due in the next 2 days · first event 10:00 AM · 4 h free for study." Sent only when something is due in 48 h or an event starts before noon |
| Study-window notification | Off | "Up next: … · due …" when a later open study window starts today |

The rules, applied in order:

1. **Late nudges.** A nudge whose time passed while the Mac was off fires at once only if it's still useful: a heads-up with at least 1 h to go, a final reminder with 30 minutes, a morning summary up to an hour late. Eave never replays a backlog.
2. **Pause nudges for today.** Heads-ups and final reminders wait until quiet hours end the next morning. Today's summary and study-window notifications are dropped.
3. **Quiet hours.** Outside study hours by default, or a custom window. A heads-up or final reminder that would land in quiet hours moves earlier, to 30 minutes before quiet hours start on the preceding active day. An 11:59 PM Tuesday deadline with the 24 h lead fires at 9:30 PM Monday, and a date-only task due Tuesday does the same. Only if that earlier time has already passed does it wait for quiet hours to end, and it's dropped if its deadline comes first. A morning summary or study-window notification in quiet hours is dropped.
4. **Focus.** Nothing fires during a running focus interval. Nudges move to its end, or are dropped if the deadline comes first.
5. **Coalescing.** Heads-ups within 15 minutes become one notification, such as "3 assignments due tomorrow".
6. **Daily cap.** At most 4 a day by default.

Each nudge has a deterministic identity, so it's delivered at most once across relaunch and reboot. A changed deadline gets a new identity. Completing a task, marking a Canvas item Done or losing read access cancels its pending nudge. Focus alerts keep priority within the system limit of 64 pending notifications.

**Actions:**

- **Start focus** brings Eave forward and starts linked focus.
- **Open** opens the task, or the assignment in Canvas.
- **Mark Done** is offered for a single Canvas item and is local.
- Tapping a summary opens Today.

**Privacy.** macOS Show Previews applies, with a generic placeholder when previews are hidden. **Show titles in notifications** is on by default. Off, the text is generic, for example "A Canvas assignment is due tomorrow at 11:59 PM." Notification text never contains URLs, IDs, notes or emails, and titles are stripped of URL-, email- and token-shaped text.

### Settings → Notifications

A new tab with:

- per-kind toggles
- lead time, from 1 hour to 2 days
- morning time
- daily limit
- quiet hours
- **Show titles in notifications**
- **Pause Nudges for Today**
- a read-only **Upcoming nudges** list
- **Send a Test Nudge**
- **Restore Defaults**

If notifications are off for Eave, the tab says so and links to System Settings. Nudges reuse the existing notification permission.

### Notch study-gap suggestion

The expanded notch Focus module shows **Up next** with the item, its course or list chip, its due time and **Start focus** while idle. It appears in study hours once an open window of at least 30 minutes has started and something is due within 72 hours. It never expands the notch or takes focus, and it can be turned off under **Settings → Notifications**. With the suggestion, the idle Focus module is 182 points tall instead of 144.

### Canvas fixes

- **Direct links.** **Open in Canvas** opens `/courses/N/assignments/M` on the connected host. Discussion checkpoints use their parent assignment. Calendar events and links that can't be mapped fall back to the feed link.
- **Course ID.** Each item stores its numeric course ID from the feed link.
  - The Canvas cache moves to record version 2 and reseeds on the first refresh.
  - Canvas-linked focus records the course ID.
  - Earlier history is backfilled after each successful refresh, from the feed's code-to-ID mapping. Only rows with no ID on the same connection are filled, and ambiguous codes are skipped.
  - Course names and colors key on the course ID, with the code as fallback. A name saved under a code still applies and moves to the ID when edited.
- **Overrides.** Section and student due dates (`event-assignment-override-N`) now appear as assignments, with the student's own due date. They open their base assignment, share its Done mark, and replace it when a feed lists both. See [ADR 0008](adr/0008-canvas-calendar-feed.md#overrides-amended-in-23).
- **"No focus logged yet"** in nudges comes from a per-item focus history query.
- **"Next 7 days"** replaces "This week" in Due Soon.

### Schema v5

One transactional, idempotent migration adds:

- a nullable `canvas_course_id` column on `focus_intervals`, with indexes by course ID and by Canvas item
- the `nudge_log` table: identifier, kind, fire time, state, delivery time, item references and an optional group

A binary older than 2.3 refuses to open a v5 database without writing to it, and 2.3 refuses newer versions the same way.

## Verification

Automated, on this Mac (macOS 27.2.1, Xcode 27.2, Swift 6.4.2):

- `./scripts/test.sh`: **173 tests in 10 suites passed**, the 123 from 2.2.1 plus 50 new. All use an injected clock and calendar, a fake notification center and synthetic data:
  - `NudgePlannerTests` (28):
    - lead-time scheduling and text
    - deterministic identity
    - delivered and covered identities never rescheduled
    - quiet hours: an 11:59 PM deadline, a date-only task and an early-morning deadline move to 9:30 PM the preceding active day; when that time has passed they wait for 8 AM or drop; custom quiet hours
    - lateness
    - focus deferral and drops
    - coalescing, including mixed sources and covered members
    - daily cap with logged deliveries
    - budget and horizon
    - pause
    - final reminders
    - morning summary content, timing and quiet-hour drops
    - generic text with titles off, and sanitizing
    - settings decoding and validation
    - notch suggestion rules and sizing
    - the optional study-window notification
  - `NudgeSchedulerTests` (7): add, replace and remove only `eave.nudge.` requests; denied permission; failed adds; the focus-alert budget; the test nudge's own prefix; delivery inference; coalesced member rows.
  - `NudgePersistenceTests` (7): the v4 to v5 migration with rows unchanged, idempotence with a column already present, fail-closed on a newer schema, the course ID on new rows, backfill, focus-logged queries and the nudge log.
  - `CanvasCourseTests` (8): link parsing, direct links for assignments, sub-assignments and other context hosts, fallbacks, overrides (classification, base mapping, shared Done marks, one item per assignment, checkpoints kept apart), names and colors keyed on the course ID, the cache version 2 reseed, and "Next 7 days".
  - Three existing tests that hard-coded the schema number now derive it from the current version.
- `./scripts/build-development.sh Release` succeeded. Eave 2.3.0 (7) passed strict signature verification with the expected bundle identifier and team, and its signed entitlements are identical to the installed 2.2.1 copy.

Review and installation:

- **Strategy review: signed off** after two fixes. Quiet-hour nudges now move earlier instead of later, and Canvas assignment overrides appear. After the fixes, `./scripts/test.sh` passed 173 tests in 10 suites, and the signed Release build again passed strict verification with entitlements identical to the installed copy.
- **Installation.** The installer replaced the installed copy with 2.3.0 (7). The installed executable is identical to the verified Release build and passes strict signature verification.

**Manual checks: deferred, verify with real deadlines in January.** None of these has been run, and none has passed:

1. **Heads-up in Upcoming nudges.** A task or assignment due tomorrow shows its heads-up in **Settings → Notifications → Upcoming nudges**, at 9:30 PM the day before when the 24 h lead would land in quiet hours.
2. **Background delivery.** With Eave in the background, the heads-up arrives at its scheduled time.
3. **Start focus from a notification.** **Start focus** on a delivered heads-up starts focus linked to that item.
4. **Completion removes a nudge.** Completing the task, or marking the Canvas item Done, removes its nudge from Upcoming nudges.
5. **Test nudge.** **Send a Test Nudge** arrives in about 5 seconds.
6. **Pause.** **Pause Nudges for Today** moves today's heads-ups to the next morning, or drops them if their deadline comes first, and **Resume Nudges** restores them.

Also in January, with the new term's Canvas feed: **Open in Canvas** opens the assignment page, course names and colors look right, and an assignment with a section or personal due date shows that date once.

## Limits

- **Early-morning deadlines** get their heads-up the evening before the preceding active day, so a 7 AM Friday deadline is announced at 9:30 PM Wednesday.
- **Delivery is inferred.** Notification Center can't report delivered versus dismissed after the fact. A nudge counts as delivered once its time has passed and it's no longer pending, or when it's shown while Eave is frontmost. A nudge suppressed by macOS settings still counts.
- **Checkpoint overrides share a Done mark.** When both checkpoints of one discussion are overridden, they map to the same parent assignment.
- **The notch suggestion needs calendar availability.** Without a complete calendar for today there are no open windows, so no suggestion.
- **Offline right after the upgrade.** The version-1 Canvas cache is ignored, so Canvas deadlines appear after the first successful refresh.
- **Course colors move once,** because they now key on the course ID.
- The study-window notification covers windows that start later today. It isn't scheduled for future days.
