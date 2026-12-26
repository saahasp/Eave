# 0008 · Canvas calendar feed

Accepted December 14, 2026. Amended by [0009](0009-deadline-presentation-and-today-focus.md) for the past-due policy, by [0010](0010-deadline-nudges.md) for direct links, the course ID and schema v5, in the 2.3 review for assignment overrides (see [Overrides](#overrides-amended-in-23)), and by [0015](0015-background-refresh.md) for the background refresh cadence.

## Context

Many students' assignment deadlines come from Canvas, and without Eave they get copied into Google Tasks by hand. Eave 2.2 needs those deadlines in Today, the notch and the menu bar, with linked focus, before spring classes start. The Canvas REST API needs either an institutional developer key for OAuth or a personal access token. Both would mean an approval process or a long-lived, broadly scoped credential.

## Decision

### Source

Eave reads the per-user **Calendar Feed** that Canvas offers under **Calendar → Calendar Feed**. It is an iCalendar document at `https://<host>/feeds/calendars/user_<token>.ics`. It needs no developer key, institutional approval, new entitlement or dependency. The existing `network.client` entitlement covers it. Eave never writes to Canvas and never mirrors Canvas items into Google Tasks.

### Secret handling

The feed URL is a bearer credential: anyone holding it can read the calendar.

- It is stored only in Keychain: service `<bundle identifier>.canvas`, a Data Protection item available only when the device is unlocked, on this device only and not synchronized. The item holds the URL and the local connection UUID.
- It never goes into preferences, SQLite, the cache file, logs, crash text, fixtures, docs or reports.
- `CanvasFeedURL` accepts only `https` (a pasted `webcal` URL is upgraded), with a dotted host, no credentials, port 443 or the default, and a `/feeds/calendars/….ics` path. Its description, debug description and reflection show only the host. Settings displays that host.
- Requests use an ephemeral `URLSession` with no URL cache, cookies or credential storage, and reject redirects. Errors are mapped to fixed categories before display, so a `URLError` and its failing URL are discarded. Any free text passes through `CanvasRedaction`, which removes the URL, its path and anything shaped like a feed token.

### Cache and identity

Each new connection gets a fresh local UUID. The projection is a versioned, atomic JSON file at `Application Support/Eave/CanvasCache/feed.json` (directory mode 0700, excluded from backups), bound to that UUID. A cache for a different UUID is ignored. Disconnecting deletes the Keychain item, the cache file and that connection's Done marks. The cache stores titles, deadlines, course codes, Canvas calendar links and the HTTP validators. It does not store the feed URL.

A refresh replaces the projection only after the whole document parses within its limits. A failed refresh keeps the last good snapshot and records a distinct state:

- **offline**: no network
- **invalid feed**: HTTP 401, 403, 404 or 410, usually because the URL was reset in Canvas
- **malformed**: the document fails structural parsing or exceeds a limit
- **server**: another HTTP failure

Stale means the last success is more than twice the normal cadence old. An assignment missing from a successful document disappears from the projection.

Refresh runs on launch, on activation or wake when due, on demand, and every 60 minutes while Eave is active (every 3 hours in Low Power Mode). Failures back off from 5 minutes, doubling up to 6 hours. (Amended by [0015](0015-background-refresh.md): the 60-minute cadence also applies while Eave is in the background, wake refreshes when due whether or not Eave is frontmost, and backoff adds up to 30 s of jitter.) A manual refresh always runs. Canvas's feed code sends no ETag or Last-Modified header. Eave still records either header if a server provides one, and sends `If-None-Match` and `If-Modified-Since`. A 304 keeps the projection and advances the last-success time.

### Parsing

A strict RFC 5545 subset lives in `EaveDomain`:

- CRLF or LF line endings, and line unfolding
- quoted parameters and text unescaping
- VEVENT `UID`, `SUMMARY`, `DTSTART`, `DTEND`, `URL` and `DESCRIPTION`
- dates as DATE, UTC, `TZID` or floating

A `TZID` resolves through a VTIMEZONE in the document when one is present:

- its `X-LIC-LOCATION`
- a fixed `TZOFFSETTO`
- yearly `BYMONTH`/`BYDAY` STANDARD and DAYLIGHT rules

Otherwise it falls back to Foundation `TimeZone`. Floating times use the Mac's time zone.

Feed content is untrusted. The document must be UTF-8 and at most 8 MB, with at most 5,000 events, unfolded lines of at most 64 KB, and balanced `BEGIN`/`END` blocks. Structural errors reject the whole document. An event without a UID or a usable DTSTART is skipped and counted.

### Classification

Canvas's open-source `CalendarEvent::IcalEvent#to_ics` builds UIDs as `event-<class name with dashes>-<id>`:

- `event-assignment-<id>`: an assignment
- `event-sub-assignment-<id>`: a discussion checkpoint, treated as an assignment
- `event-assignment-override-<override id>`: an assignment, or a checkpoint, whose due date comes from a section or student override. Before 2.3 these were wrongly ignored; see [Overrides](#overrides-amended-in-23).
- `event-calendar-event-<id>`: a course or personal calendar event

Other UIDs, such as appointment slots, are ignored. Assignments are shown by default. Calendar events are an off-by-default option, because class meetings usually already appear in Google Calendar.

Canvas appends ` [<course code>]` to the summary when the item belongs to a course. Eave takes the trailing bracketed text as the course code and keeps the full title. Canvas emits dated items as UTC instants and all-day items as `VALUE=DATE`. Eave keeps an instant as an instant (for example 11:59 PM local) and a date as a civil date. `URL` is a Canvas calendar link and is opened only if it uses `https`.

### Local state

The productivity snapshot gains one optional `canvas` field, so older snapshots decode unchanged. It holds:

- **Done marks**, keyed by connection UUID and UID. The feed has no submission status, so Done is local. A marked item leaves due work and can be undone. Marks for a UID that is absent from a successful full document are pruned, and disconnecting removes all of that connection's marks.
- **Course display names**, keyed by course code. These outlive a connection.
- The **calendar-events toggle**.

### Linked focus and history (schema v4)

A focus started from a Canvas item uses the existing serialized controller with the item title as the objective. The timer stores a `linkedCanvas` reference: connection, UID and course code at start. Schema v4 adds nullable `canvas_connection`, `canvas_uid` and `course_code` columns to `focus_intervals`, plus a partial index on `(course_code, ended_at)`.

The migration follows ADR 0007:

- It runs in one transaction.
- It is idempotent, so it skips columns that already exist.
- It leaves existing rows unchanged.
- It fails closed: 2.1.1 refuses a v4 database without writing, and the supported rollback is to reinstall 2.2 or later.

Google-linked rows are unchanged. Breaks carry no reference. The store offers a query by course code.

## Known limits

- There is no submission or grade status.
- Assignments without a due date are not in the feed.
- The feed covers roughly 30 days back to 366 days ahead, with at most 1,000 assignments and 1,000 calendar events. Older history comes only from Eave's own focus rows.
- A Canvas course code is a display string chosen by the institution. It can change between terms, and cross-listed courses may share or split codes. Analytics should treat a course code as a label rather than a stable course ID.
- Section overrides appear as separate UIDs with titles like "Title (Section)".
- Regenerating the feed in Canvas invalidates the stored URL, which shows as **Invalid feed** until the new URL is pasted.

## Alternatives

- **Canvas OAuth:** rejected. It needs an institution-approved developer key.
- **A personal access token:** rejected. It is broader, long-lived and would require API pagination and term handling.
- **Mirroring into Google Tasks:** rejected for 2.2. It would make Canvas data writes to Google and duplicate ownership.
- **Storing the projection in SQLite:** rejected. The Google read caches already use per-connection atomic files, and the projection is disposable.

## Overrides (amended in 2.3)

Verified against Canvas's `CalendarEventsApiController#public_feed` and `CalendarEvent::IcalEvent#to_ics`:

- For a user enrolled as a student, each assignment passes through `overridden_for(user)` and produces exactly one event. Its `DTSTART` is the student's effective due date.
- When an applied override has its own due date, `to_ics` rewrites that one event's `UID` to `event-assignment-override-<override id>` (from the `AssignmentOverride` class name) and appends the override's title to the summary, for example `Problem Set (Section B) [CODE]`. The `URL` is left unchanged, so its fragment still names the base assignment (`assignment_<id>`), or the parent assignment for a checkpoint.
- Teacher and observer feeds go through `all_dates_visible_to` instead, and can list the base assignment beside one event per override.

Eave therefore:

- classifies override UIDs as assignments
- takes the assignment ID from the link fragment, for direct links and Done marks
- keys an override's **Done mark** on its base assignment, `event-assignment-<id>`, so a mark carries over when Canvas adds or removes the override, and pruning keeps it while either form is in the feed
- keeps only the override when a feed lists a base assignment beside an override of it. Checkpoints (`event-sub-assignment-`) are never collapsed, because two checkpoints share their parent's fragment.

**Limits.** Overrides of both checkpoints of one discussion share the parent's Done mark. The displayed title keeps Canvas's appended override name.
