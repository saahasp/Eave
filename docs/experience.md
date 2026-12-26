# Product and UX

Use macOS typography, sidebars, menus, materials and standard window behavior. Take inspiration from Apple’s hierarchy, Linear’s information density, and Raycast’s keyboard flow. Give Eave its own look through restrained color, aligned layouts and subtle motion. Focus uses large tabular digits with high contrast. Respect system appearance, Reduce Motion, Increase Contrast and text sizing. Use native controls when they fit.

## Dashboard

- **Today** opens with the date, a short greeting and one briefing line, followed by **Up next** and two columns: Due Soon on the left; Schedule, Focus and Countdowns on the right. The columns stack when the window is narrow. See [Today structure](#today-structure-221). Quick capture names authorized destinations.
- **Tasks** offers an Inbox, smart views, and individual Google lists. A task inspector shows notes, subtasks, its provider list, and pending status. It links to a focus session or opens study planning in Calendar. Authorized rows offer completion, inline rename, and detailed editing. Due dates remain calendar dates.
- **Calendar** fills the content area like Today (2.3.1). One header row holds ‹ ›, Today, the date title, the Day/Week/Month/Agenda picker, the Calendars filter and New Event, and wraps when narrow. Timed events use overlap lanes, and all-day events and deadlines use separate bands. Local study sessions and today's open study windows appear on the grid, and the Due band includes Canvas. Inspect events and open their source links when present. Creating, moving and resizing supported events open a draft for review. See [Calendar structure](#calendar-structure-231).
- **Reminders** provides source navigation, search, date-based grouping, completed items, and read-only details. Authorized lists support direct capture, completion, and editing. Apple Reminders retains ownership.
- **Focus and Countdowns** provides configurable presets, custom durations, Pomodoro breaks, and upcoming dates. Since 2.4, Focus has a progress ring with the end time and Pomodoro round dots, an optional "What are you working on?" intent, **+5 min**, and an **Insights** section: week navigation, a daily bar chart with an optional goal line, a streak, and focus time by course and by task. See [Eave 2.4](eave-2.4.md). A task-linked timer can reopen its exact task. Countdowns group upcoming, past-due, and completed items and support explicit time zones for date-only or timed targets.
- **Internships** uses a searchable table with company, role, status, deadline, next action and link. Keep notes and history in a detail view. Add deadlines to Today without mirroring them into Google automatically.
- **Settings** groups appearance and keyboard shortcuts, focus preferences, deadline nudges under Notifications, accounts and sync status, and collection controls. Integrations connect individually. Empty views offer a single relevant action. Offline views distinguish cached data from pending changes.

## Menu bar and launcher

The menu bar offers a stable icon, a focus readout while active where space permits, pause/resume, quick presets, Today and Quit. Render active digits together. Since 2.4 its window is a mini-dashboard: a focus card, the current or next event, the next three deadlines, today's focus total and a footer with Open Eave, Go to, Command Bar, Settings and Quit. An optional icon badge for deadlines within 3 hours is off by default. The launcher opens through a configurable shortcut, menu bar or app menu. Typed search spans commands and the local projections the user has enabled. Groups include Focus, Tasks, Calendar, Countdown and Internships. Up/down, Return and Escape handle selection, execution and dismissal. Preserve previous app focus on cancel. Commands that delete, send, or share provider data show the destination and require confirmation.

## Notch and visible timer

Prototype an opt-in, nonactivating AppKit surface. Use safe geometry beside or immediately below the housing. Render the full countdown string within a single unobscured rectangle, with hit targets confined to its own visible frame. Keep the surface compact and static unless the state changes. Provide a menu bar entry and a small floating timer panel for displays and Spaces where placement is unavailable. On lock screen, rely on macOS and authorized notifications. On full-screen spaces and auto-hidden menus, use the panel only where the system allows it. Avoid stealing keyboard focus or covering system status items.

Test 00:09, 59:59, 01:00:00 and the longest supported format on the actual Mac at multiple display scalings, with an external unnotched monitor and in clamshell mode. Text must be wholly visible on every supported surface. If the notch cannot satisfy that gate for a configuration, switch to the timer-panel fallback. The menu bar alone may hide items when space is tight.

## Accessibility

Every interactive control has a VoiceOver label, visible keyboard focus and a keyboard path. Source, pending sync and conflicts use text or symbols alongside color. Timer digits expose meaningful values without announcing each tick. Verify common flows with VoiceOver, keyboard only, Reduce Motion and increased contrast.

### Daily Productivity 2.0 notch

On a display with a housing the notch is one black island around the camera housing, and it morphs outward and downward into the module panel ([ADR 0022](adr/0022-island-notch.md)). Hover opens a preview after a short dwell and allows pointer travel into the panel. Clicking pins the panel. Escape dismisses it when Eave receives keyboard input. Reduce Motion snaps between states. Focus keeps its session when switching between the notch, menu bar and workspaces. Active playback from an already authorized player appears below Focus, Tasks and Calendar. Camera and new player access still require explicit actions. The notch is opt-in under Settings → Notch.

### Daily focus and mirror

Use cyan for focus, mint for a short break, purple for a long break and green for completion. Pair each with a named phase and symbol. Retain the next action until the user acts. Only the temporary highlight expires. Keep the top center fixed during resizing and skip motion when requested. The mirror defaults to a centered crop with Fit and Mirror controls. Hover alone never selects a camera.

### Daily Intelligence

Use Today for a short briefing, Now and Next, a timeline of commitments and local study work, and compact due work. At wider widths, put due work beside the timeline. Eave 2.2.1 replaced the three manual priorities with an automatic Up next row. The priorities data is kept but hidden (ADR 0009). Keep focus and countdown controls within reach. The command bar uses a native floating panel, immediate input focus, arrow navigation, Return and Escape. Capture presents editable details and the destination before any provider write. See [Eave 2.1](eave-2.1.md).

## Design system (2.2.1)

`Sources/Eave/DesignSystem.swift` defines the shared tokens. Today, Focus, the notch and the window chrome use them. Other screens adopt them when they are next changed. Calendar adopted them in 2.3.1, and Settings, Tasks and Canvas in 2.4.

- **Spacing:** 4, 8, 12, 16, 24 and 32 points (`JSpace`).
- **Corner radii:** 6 for controls and chips, 10 for rows, 16 for sections (`JRadius`).
- **Text roles:** display, title, headline, body, secondary and caption, all on Dynamic Type styles (`JFont`). Only the timer digits use a fixed size, with rounded tabular figures.
- **Accent:** one accent for sidebar selection, buttons, links and progress. It comes from the `AccentColor` asset (teal, with dark and high-contrast variants) declared as the app's global accent. macOS applies it when the system accent is Multicolor and otherwise uses the user's chosen accent. The previous hand-coded teal and cyan accents are gone.
- **Phase colors:** cyan for focus, mint for a short break, purple for a long break, green for complete and orange for skipped, always paired with the phase name and symbol.
- **Source and course colors:**
  - Google Tasks is blue, Canvas orange and Reminders indigo.
  - Each Canvas course gets one of eight system colors from a stable hash of its Canvas course ID, or of its code when the ID is unknown (2.3). The chip always shows the course label.
  - A course code of exactly five digits is shown as `XX-XXX`. A custom name from Settings overrides it.
- **Components:**
  - a section header
  - a chip with a color dot and text
  - a row with a hover highlight whose actions appear on hover or keyboard focus. Every row action is also in the context menu and the accessibility actions.
- **Containers:** one level only. Sections are separated by spacing and type, not borders. The only tinted surface on Today is Up next.
- **Motion:**
  - timer digits use a numeric content transition
  - phase colors cross-fade
  - completed and Done rows slide out
  - disclosure groups animate open and closed
  - Calendar modes crossfade, period navigation slides slightly in the direction of travel, and calendar hover highlights ease in (2.3.1)

  Reduce Motion removes all of these. Nothing animates while idle, and visible timers tick at most once per second.

## Window chrome (2.2.1)

The standard macOS 26 toolbar and sidebar carry Liquid Glass. The toolbar shows the page title and page-level actions, such as Calendar's sync status and Refresh. Content no longer repeats a large page title. The sidebar shows Reminders only when **Settings → General → Show Apple Reminders** is on. By default that's on only if Reminders access is granted and at least one list has reads enabled. Hiding it removes Reminders from the sidebar, Due Soon, the notch and capture destinations, and leaves the permission and data unchanged.

## Today structure (2.2.1)

- **Header:**
  - the date
  - a smaller greeting
  - one briefing line from real data, for example "Flight in 1 h 36 m · 3 due this week · 25 min focused today". The focus total comes from today's focus history.
- **Up next:** one automatically ranked item, in this order:
  1. the task of an open planned study block
  2. overdue items, with Canvas items only within their 48-hour window
  3. the soonest deadline across Google Tasks and Canvas

  The row has title, chip, due text and **Start focus**, which links the session to the item. Open and Complete or Mark Done are secondary actions.
- **Due Soon (left):**
  - Groups: Overdue, Today, Tomorrow and Next 7 days. About eight rows show before "N more".
  - A collapsed **Past** group holds Canvas items missed more than 48 hours ago, followed by **Marked Done** with Undo.
  - Rows show the title, a course or source chip and the due time.
  - The empty state considers every enabled source.
- **Right column:**
  - **Schedule:** the study-time summary, then one timeline (2.3.1): "N earlier", anything in progress, a single Now marker such as "Now · 3:36 PM · free until 4:10 PM" (with Plan when a study window starts now), the next event marked "Next · in 34 m", then later study windows and events. Events show a calendar color dot and time, with the account in the expanded row. Events marked free in Google say "Shows as free": they leave study windows open but still bound "free until" and appear as Next.
  - Compact **Focus**.
  - **Countdowns**.

## Calendar structure (2.3.1)

- **Page:** no card. The header row is ‹ ›, **Today**, the date title, the view picker, **Calendars** and **New Event**. Sync status and Refresh are in the toolbar.
- **Keyboard:** ⌘← and ⌘→ for the previous and next period, ⌘T for today, and ⌃⌘1–⌃⌘4 for Day, Week, Month and Agenda, because ⌘1–⌘6 switch workspace pages. These work only while Calendar is visible.
- **Events:** a leading bar and tint in the Google calendar color, or the stable fallback palette. Blocks show the title, the time, and the location when it fits. Free events are dashed, lighter and labelled "Free". Accounts and calendar names appear only in the inspector.
- **Study:** local sessions are dashed accent blocks with a book symbol, labelled "Study · Local". Today's open windows are a faint "Open · 2 h" band, with Today's availability and freshness rules. **Show study time** in the Calendars menu turns both off.
- **Deadlines:** the Due band holds Google Tasks, Reminders and open Canvas assignments, excluding Done, baseline and Past. It shows times and course colors. **Show deadlines** turns it off.
- **Month:** colored pills with times, "+N more", and the selected day in the accent. **Agenda:** sticky day headers with Today's row style.
- **Now:** a red line with a dot and a time label in the gutter. Day and Week open about an hour before now on today, otherwise at the start of study hours.

## Canvas past-due presentation (2.2.1)

The feed has no submission status. Each connection gets a baseline: at connect time, or at the first 2.2.1 launch for a connection made earlier. Deadlines before the baseline are resolved and hidden without Done marks. After the baseline, a missed deadline stays Overdue for 48 hours, then moves to the collapsed Past group in Due Soon, where it can still be opened, focused or marked Done. Past items don't count in the briefing, the notch, the menu bar or Up next. See [ADR 0009](adr/0009-deadline-presentation-and-today-focus.md).

## Deadline nudges (2.3)

Nudges should feel like a thoughtful reminder, not noise. A heads-up arrives a day before each open deadline and names it relative to when it arrives: "Problem Set 3 · CS 210 is due tomorrow at 5:00 PM. No focus logged yet." A morning summary arrives only when there is something to say. A nudge that would land in quiet hours (outside study hours by default) arrives 30 minutes before they begin instead, so an 11:59 PM deadline is announced at 9:30 PM the evening before. Nudges also wait for running focus to end. Heads-ups close together arrive as one, and there are at most four a day. Each notification offers **Start focus** and **Open**, and a Canvas item also offers **Mark Done**. **Settings → Notifications** holds every choice, including **Show titles in notifications**, **Pause Nudges for Today**, a read-only **Upcoming nudges** list and **Send a Test Nudge**. See [ADR 0010](adr/0010-deadline-nudges.md).

### Notch study-gap suggestion

In study hours, once an open study window of at least 30 minutes has started and something is due within three days, the idle notch Focus module replaces "Ready to focus" with **Up next**: the item, its chip, its due time and **Start focus**. It follows the Up next ranking. It appears only when the notch is already open, never expands it or takes focus, and can be turned off.
