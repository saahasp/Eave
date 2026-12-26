# Notch Calendar, meeting notifications and weather (2.6)

The calendar and weather stream of Eave 2.6 · Notch Platform. The pure logic is in `EaveDomain` (`NotchCalendar.swift`, `MeetingLinks.swift`, `MeetingAlerts.swift` and `Weather.swift`), and `NotchCalendarTests` covers it. Weather is recorded in [ADR 0021](../adr/0021-weather.md).

## What shipped

### Calendar module (`NotchCalendarModule.swift`)

The panel is now 640 × 336 points by default (it was 580 × 302). It has two columns.

- **Mini-calendar (left).** It shows six weeks starting on the locale's first weekday, with month arrows.
  - Each day can show up to three event dots (circles) and a deadline dot (an orange diamond). The two kinds differ by shape as well as color, and a legend sits underneath.
  - Event dots use the same calendar projection and coverage as Today. Days without synced coverage show no dots, and VoiceOver says "events not synced".
  - Deadline dots come from open Google Tasks and Canvas work (`OpenWork.entries`, the Up Next and nudge source).
  - Click a day to select it. With the grid focused, the arrow keys move a day or a week.
- **Glance (right, top).** This is the lead event. A meeting in progress that has a link wins. Otherwise it's the next timed event.
  - It shows a countdown ("in 12 min", "2 h 5 min", "12 min left"), the title, the time and the calendar.
  - **Join Zoom**, **Join Google Meet** or **Join Teams** opens the meeting in one click. Without a link, **Open** goes to the event on Google Calendar.
- **Day header.** It names the day (Today, Tomorrow, Yesterday or a date), with the weather beside Today. Then come ‹ **Today** › day navigation, **+** for a new event, and **Open in Calendar**, which opens that day on the main window's Calendar page.
- **Agenda.** It lists the selected day's events (Join and Open per event, past events dimmed), then a **Due** list of Google Tasks and Canvas work due that day. Clicking an item opens the task in Tasks or the Canvas page.
- **Quick event.** **+** swaps the agenda for a compact form with a title, a start time on the selected day (the next quarter hour today, otherwise 9:00) and a length (15 minutes to 2 hours).
  - It writes through `GoogleWrites.enqueue`, exactly like the Calendar page.
  - The calendar choices are the Calendar page's own destinations: owned calendars on the primary account where `canEditCalendar` is true.
  - With several approved calendars, a picker appears, and it remembers the last one.
  - With none, the form explains how to approve one under Settings → Collections and offers **Open Calendar**.
  - Approval is checked again at enqueue, so nothing bypasses it.
- **Meeting links.** `MeetingLink.detect` keeps the existing rule (any `https` conference link from Google wins). It adds Zoom (`zoom.us`, `zoomgov.com`), Google Meet and Teams (`teams.microsoft.com`, `teams.live.com`) links found in the event location. Only `https` links on those exact hosts are taken from free text, and links with embedded credentials are refused.

### Meeting start notifications (`MeetingAlerts`)

- **Scope.** They're on by default for events with a meeting link. **All timed events** and **Off** are the other choices. They fire 1 minute before the start by default, or 2, 5, 10 or 15 minutes.
- **What's scheduled.** Identifiers are `eave.meeting.` plus a digest of the event ID and start, so notification content carries no event data.
  - Events within the next 24 hours qualify, up to 8 pending at a time, and the same event in two calendars gets one notification.
  - The body says "Starts at 10:00 AM · Zoom" and never includes a URL or calendar name.
- **Nudge rules that apply.** They follow **Show titles in notifications** (off: "Meeting starting soon"), the day's nudge pause, and custom quiet hours.
  - The default quiet hours (outside study hours) don't apply, since an accepted evening meeting still deserves its reminder.
  - Fire times inside custom quiet hours are skipped, not moved.
- **Rescheduling.** It re-plans 1.5 s after any change to the calendar snapshot, these settings or the nudge settings, and just after each notification fires. As the 24-hour window moves, it also re-plans at least every 6 hours (a sleeping task with tolerance, not polling).
- **Restore.** It waits until the Google caches and local state restore, so launch doesn't remove and re-add requests.
- **Actions.** **Join** looks the meeting link up in the current calendar snapshot and opens it. Clicking the notification opens that day on the Calendar page.

### Weather (`NotchWeather.swift`)

Weather is off by default. See ADR 0021 for the service, privacy and cadence. Settings → Notch → Calendar and weather has:

- **Show weather beside today's schedule.** Turning it on asks for When In Use location, once. Turning it off deletes the cached forecast.
- **Temperature.** Automatic (from the locale), °C or °F.
- **Show weather in the closed notch.** An ambient 72-point activity with the symbol and temperature, off by default.

## Edits outside this stream's files

All three are minimal and need the coordinator's review:

- `ProductivityApp.swift`: the notification delegate routes `eave.meeting.` responses to `MeetingAlerts.handle` (6 lines).
- `NudgeCoordinator.swift`: `start()` registers `NudgeCategory.all.union(MeetingAlerts.categories)`. Registering categories replaces the whole set, so two separate registrations would race and drop one set's actions.
- `WorkspaceViews.swift`: `ProductivityWorkspace.open(.calendar)` takes a pending day from `NotchCalendarRoute`, so **Open in Calendar** lands on that day.

## Tests

`NotchCalendarTests` (`./scripts/swift-local.sh test --filter NotchCalendarTests`) has 14 tests:

- **Month grid.** First weekday (Sunday, Monday and Saturday starts), six weeks, and one cell per civil day across DST in Havana (midnight skipped), New York and London. It also covers day and month moves across DST.
- **Dot aggregation.** Overnight and multi-day all-day events, duplicate calendars counted once, the three-dot cap, uncovered days, and instant deadlines placed on their civil day.
- **Meeting-link parser.** Conference-data precedence, Zoom, Meet and Teams in location, a bare `zoom.us` link upgraded to https, and rejection of look-alike hosts, other hosts, plain http, credentials and `javascript:`.
- **Glance.** The lead choice and the countdown text.
- **Quick event.** Default starts, validation and the event fields.
- **Notification scheduling.** Scope, lead time, past and too-soon events, the 24-hour horizon, duplicates, titles hidden, body text, custom quiet hours, the paused day, the cap, stable identifiers, and the pending-request diff (keep, replace, remove, ignore other prefixes).
- **Weather.** The WMO-to-SF Symbol table (day and night), Open-Meteo decoding of a synthetic fixture (with no coordinates in the cache), malformed responses, request rounding, units and the cadence and freshness rules.

## Surfaces for the render gallery

The coordinator should add these surfaces. They rendered correctly from a temporary edit that was then reverted.

- `notchSurface("notch-calendar", model: idle, module: .calendar)`.
- The same surface with weather on: register `notch.calendar.weather = true` and a `notch.calendar.weatherCache` encoding a `WeatherReport` fetched 10 minutes before `fixtures.now`.
- `notchSurface("notch-compact-idle", model: idle, module: nil)`, with `notch.calendar.weatherInTab = true`. Widen it to 156 points so the deadline and weather activities both fit.
- Settings → Notch (`selectTab(5, titled: "Notch")`, about 1,400 points tall).

The quick event form can't be pressed open in the gallery, since there's no accessibility tree. The preview write path refuses writes, so the gallery shows the "No calendar is approved" state.

## Manual checks

1. Open the notch Calendar module. Check the dots against the Calendar page for this month and next. Click days, use ‹ Today ›, and focus the grid with Tab and use the arrow keys.
2. With a meeting in progress, or one with a Zoom, Meet or Teams link coming up, check the glance shows **Join …** and that it opens the meeting.
3. Press **+**, enter a title, then **Add Event** with an approved calendar. Confirm it appears in Google Calendar after sync. With approvals removed, confirm the form explains and **Open Calendar** lands on the selected day.
4. **Open in Calendar** on a future day opens the main window's Calendar page on that day.
5. Create a test event with a Meet link 3 minutes out. A notification should arrive about 1 minute before the start. Check that **Join** opens the meeting, and that clicking the notification opens Calendar. Then check that deadline nudge actions (Start focus, Open, Mark Done) still appear, since the categories are now registered together.
6. Turn on weather. macOS should ask for location once. Check the reading beside Today and its tooltip, then °C and °F, then the closed-tab weather. Deny location and check the Settings message. Turn weather off and confirm the reading disappears.
7. VoiceOver: day cells read "Tuesday, October 13, today, 3 events, 1 deadline". The weather reads in words. The Join buttons name the meeting.
8. Check Increase Contrast (today and selected rings, focus ring) and Reduce Transparency in the module.
