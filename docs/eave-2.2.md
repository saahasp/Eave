# Eave 2.2 · Canvas deadlines

Eave 2.2 brings Canvas assignment deadlines into Eave read-only, wherever you already look, and links focus sessions to courses for 2.3 analytics. It adds no OAuth, API tokens, entitlements, dependencies or writes to Canvas. See [ADR 0008](adr/0008-canvas-calendar-feed.md).

## Using it

1. In Canvas, open **Calendar → Calendar Feed** and copy the URL.
2. In Eave, open **Settings → Accounts → Canvas**, paste the URL into the secure field and click **Connect**. Eave fetches the feed once. If that fetch succeeds, it saves the URL in Keychain and shows the Canvas host, assignment count, course codes and last update.
3. The section also offers:
   - **Refresh**
   - **Disconnect…**, which asks for confirmation, removes the Keychain item, the saved deadlines and Done marks, and keeps focus history
   - **Show Canvas calendar events**, off by default
   - **Course names**, a display name for each course code

Canvas deadlines appear in:

- **Today → Due Soon.** One list sorted by deadline, merged with Google Tasks, in **Overdue**, **Today** and **Next 7 days** groups. Canvas rows show a graduation-cap "Canvas · course" label, the relative due time, and **Open in Canvas**, **Mark Done** and **Start Focus**. Done items move to a collapsed **Marked Done** group with **Undo**. The briefing counts Canvas deadlines today and overdue.
- **The notch Tasks module.** A Canvas group shows up to four upcoming deadlines with course and relative time, plus the same actions.
- **The menu bar menu.** The next two deadlines appear while the menu is open. The timer readout is unchanged.

Relative times refresh at most once a minute and only while their surface is visible. **Start Focus** uses the usual focus length and records the item's UID and course code with the session.

## Behavior

- Eave refreshes on launch, on activation or wake when a refresh is due, on demand, and hourly while active (every 3 hours in Low Power Mode). Failures back off from 5 minutes up to 6 hours.
- A failed refresh keeps the saved deadlines and shows offline, invalid feed, unreadable calendar or Canvas-unavailable states. **Invalid feed** usually means the feed was reset in Canvas, so paste the new URL.
- Deadlines older than two missed refreshes are marked with their last update time.
- Canvas failures never affect Today, the timer or Google sources.
- An assignment removed from the feed disappears on the next successful refresh, along with its Done mark.

## Verification

Automated, on this Mac (macOS 27.2.1, Xcode 27.2, Swift 6.4.2):

- `./scripts/test.sh`: **115 tests in 5 suites passed** (97 from 2.1.1 plus 18 new). The two v3 history tests that asserted the schema version now expect v4.
  - `ICalendarParserTests` (7) covers:
    - folding and escaping with CRLF and LF
    - every DTSTART form (DATE, bare date, UTC, `VALUE=DATE-TIME`, TZID, quoted TZID, floating, `TZID=UTC`)
    - VTIMEZONE rules, `X-LIC-LOCATION` and fixed offsets
    - a DST boundary checked against Foundation
    - an 11:59 PM deadline
    - skipped events
    - oversize, too-many-events, non-UTF-8 and malformed input
  - `CanvasTests` (11) covers:
    - feed URL validation
    - redaction across description, debug, reflection, dump, failure messages and free text
    - classification and course codes
    - the cache round trip and connection binding, with no URL in the cache file and the backup exclusion set
    - refresh outcomes (200, 304 with validators, 401, 404, offline, malformed, 503, oversize)
    - keeping the last good snapshot
    - removal and pruning
    - Done marks with undo and connection scoping
    - the due-work merge and ordering with Google Tasks
    - the v3→v4 migration from a fixture
    - Canvas-linked history queried by course

- `./scripts/build-development.sh Release` succeeded. Eave 2.2.0 (5) passed strict signature verification with the expected bundle identifier and team. Its signed entitlements are identical to the installed 2.1.1 copy, so 2.2 adds no entitlements.

Installation and live checks, on the installed build:

- The installer replaced the installed copy with 2.2.0 (5). The installed executable is identical to the verified Release build and passes strict signature verification.
- **Connect: passed.** The real feed connected, and Settings showed the correct assignments and course codes.
- **Deadline accuracy: passed.** A known deadline showed the correct date and time in Today.
- **Mark Done and Undo: passed.**
- **Canvas-linked focus: passed.** A Canvas-linked focus session increased the Focus history count.
- **Offline: passed.** In Airplane Mode, Today kept the saved deadlines and showed the offline note.
- Still open from earlier releases: full-screen Spaces, spoken VoiceOver, Reduce Motion, and the physical command bar shortcut.

## Limits

- The feed has no submission or grade status. Done is a local mark.
- Assignments without a due date are not in the feed.
- The feed covers roughly 30 days back to 366 days ahead, with at most 1,000 assignments.
- Course codes are institution display strings and can change between terms. Treat them as labels.
- Section overrides appear as separate items titled "Title (Section)".
- Canvas's feed code sends no ETag or Last-Modified, so every refresh downloads the whole feed. Validators are used if a server sends them.
