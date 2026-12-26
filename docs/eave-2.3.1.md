# Eave 2.3.1 · Calendar polish

Eave 2.3.1 is a presentation pass on Calendar and Today's Schedule. It changes no providers, sync behavior, Calendar write semantics, schema, entitlements, permissions or dependencies. Study time and deadlines on the calendar are display only, and nothing new is written to Google Calendar.

## What changed

### Calendar page

- **No card.** The calendar fills the content area like Today, with the same margins and maximum width. The leftover divider is gone. Day and Week grow to the window height instead of a fixed 470-point viewport.
- **One header row:** ‹ ›, **Today**, the date title (click it to jump to a date), the Day/Week/Month/Agenda picker, the **Calendars** filter and **New Event**. When the window is narrow, the header wraps to two rows, then three. Sync status and Refresh stay in the toolbar.
- **Calendars filter.** It adds **Show study time** and **Show deadlines**. Both are on by default and are stored locally in preferences.
- **Keyboard:**

  | Shortcut | Action |
  | --- | --- |
  | ⌘← / ⌘→ | Previous / next day, week or month |
  | ⌘T | Today |
  | ⌃⌘1 – ⌃⌘4 | Day, Week, Month, Agenda |
  | ⌘N | New Event (unchanged) |

  The view-mode shortcuts use Control-Command because ⌘1–⌘6 already switch workspace pages. The other shortcuts don't conflict with the workspace, Focus (⌘⇧F, ⌘⇧P, ⌘⇧Space), capture (⌘⇧N), Refresh (⌘R), the command bar (⌃⌥Space) or standard menu and system shortcuts. `CalendarKeyCommand` holds the table, and a test checks it against those reserved shortcuts. The shortcuts work only while Calendar is the visible page. Each visible control names its shortcut in its help tag.

### Events

- Blocks show the title, then the time, then the location when there's room. Short events fit the title and time on one line. The account email and calendar name are gone from blocks and remain in the inspector.
- Color is a leading bar and a light tint in the Google calendar color. Without a valid provider color, the stable fallback palette from earlier releases is used (`CalendarColor`).
- Free events (Google transparency) get a lighter, dashed outline and the word "Free" in the block. The inspector says "Shows as free".
- Overlap lanes, the all-day band and the Due band behave as before, with design-system spacing, radii and text styles. Today's date sits in a red circle in day headers and month cells.
- **Month:** each day shows up to three event pills, each with its color and start time, then "+N more". The selected day is highlighted in the accent color. The selected day's agenda is listed below the grid.
- **Agenda:** days with sticky headers, using Today's Schedule row style. Agenda still shows the seven days from the selected date.
- **Current time:** the red line now has a dot and a time label in the hour gutter.
- **Hover:** blocks brighten and outline. The pointer shows a link cursor for read-only events, an open hand for events you can drag, and a resize cursor on the resize handle.
- **Initial scroll:** Day and Week open about an hour before now when the period includes today. Otherwise they open at the start of study hours.

### Study time and deadlines on the calendar

- **Study sessions.** Planned sessions from the local daily plan appear in Day and Week with a book symbol, a dashed accent outline and "Study · Local". Agenda and Month's day list show them as rows. Clicking one opens details with Open Task, Start Linked Focus and Remove Session, the same actions Today offers. The details say the session is local to Eave and not on Google Calendar.
- **Open study windows.** Shown for today only as a faint accent band labelled, for example, "Open · 2 h". They come from the same `TodaySchedule` calculation as Today, so they need fresh, complete availability. They use every enabled calendar, including calendars hidden by the filter.
- **Deadlines.** The Due band lists Google Tasks, Reminders and open Canvas assignments. Done, baseline-resolved and Past Canvas items are excluded (`CalendarDeadlineBand`). Timed deadlines show their time. Canvas deadlines use the course color, and the course chip appears in Day and Agenda. Week columns show a compact pill with the course in its help tag and accessibility label. Clicking a deadline opens Tasks, Reminders or Today. For Canvas, **Open in Canvas** is in the context menu.

### Today Schedule

The separate Now and Next rows and the extra "Now · time" marker are now one timeline (`ScheduleTimeline`):

1. "N earlier" holds finished events and sessions.
2. Anything in progress, marked "Now · 20 m left".
3. A single Now marker, such as "Now · 3:36 PM · free until 4:10 PM". "Free until" follows the existing rule: free events leave study time open but still end it. The marker drops "free until" during a busy event or study session. When a study window starts now, its **Plan** button is on the marker rather than on a separate row.
4. The next event, marked "Next · in 34 m", with "Shows as free" when it applies.
5. Later study windows with **Plan**, and later events and sessions, in time order.

When nothing else starts today, a final line names the next commitment in the synced days. The study-time summary wraps. The briefing line and Up next are unchanged.

### Motion

- Switching modes crossfades.
- Moving to another period slides the content 24 points in the direction of travel and fades it in.
- Hover highlights ease in.

Reduce Motion removes all of these. Nothing animates while idle. The current-time line and open windows update once a minute.

## Tests

`CalendarPresentationTests` uses a fixed time zone, fixed dates and synthetic data. It adds 11 tests:

- provider color and the stable fallback palette
- study sessions projected by day, open windows for today only, and stale coverage withholding them
- the Due band merging Canvas and Google Tasks without Done, baseline and Past items
- the Schedule timeline: one Now marker, no duplicate next event, the current window joining the marker, and "free until" consistent with Now and Next
- the shortcut table

The existing Calendar mutation tests are unchanged and pass.

## Verification

| Check | Result |
| --- | --- |
| `./scripts/test.sh` | 184 tests in 11 suites passed: 173 existing and 11 new |
| `./scripts/build-development.sh Release` | Succeeded. Strict signature verification passed, the expected bundle identifier and team, entitlements identical to the installed copy |
| Install the signed build | Installed 2.3.1 (8) after quitting Eave. The executable hash matches the build and strict verification passed |
| Strategy design review (screenshots of Calendar Day for today, Week, Month and Today's Schedule) | Pending: optional screenshots requested |

### Deferred manual checks

None of these has been performed:

- **Reduce Motion.** With it on, mode switches, period navigation and hover show no animation.
- **VoiceOver.** Header controls, event blocks, study sessions, open windows, deadlines and month cells read sensibly, and every control is reachable.
- **Keyboard.** ⌘←, ⌘→, ⌘T and ⌃⌘1–⌃⌘4 work on Calendar and nowhere else, and Tab reaches every header control.
- **Narrow window.** The header wraps without clipping, and the toolbar's "Synced" time stays readable.
- **Drag and resize.** Moving and resizing editable events still open a reviewed draft, as in 2.3.

## Decisions

- ⌘1–⌘4 already belong to the workspace, so the modes use ⌃⌘1–⌃⌘4.
- Calendar shortcuts come from hidden buttons on the Calendar page, not the menu bar, so they apply only while Calendar is visible.
- The study window containing now joins the Now marker, so "free until" isn't repeated as a separate row.
- Reminders stay in the Due band alongside Google Tasks and Canvas.
- Month pills show events only. The selected day's list below the grid shows its deadlines and sessions.
- The toolbar's sync text is unchanged. Clipping at narrow widths is a manual check.
