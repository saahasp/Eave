# Eave 2.2.1 · Today and Focus polish

Eave 2.2.1 fixes four ways Today's data looked wrong, adds a shared design system, and reworks the layout of Today, Focus, the notch and the window chrome. It changes no provider writes, OAuth, entitlements, sync semantics or schema. See [ADR 0009](adr/0009-deadline-presentation-and-today-focus.md).

## What changed

### Trust fixes

- **Canvas past-due policy.** Each Canvas connection has a baseline: the connect time, or the first 2.2.1 launch for a connection made earlier. Deadlines before it are resolved without Done marks, which clears last semester's overdue items. A missed deadline stays Overdue for 48 hours and then moves to a collapsed **Past** group in Due Soon, where it can still be opened, focused or marked Done. Past items don't count in the briefing, the notch, the menu bar or Up next. Google Tasks overdue behavior is unchanged.
- **Free events.** Events marked free in Google still leave study windows open. Now's "Free until" stops at the next timed event of either kind, Next shows it, and Today labels it "Shows as free".
- **Up next.** An automatic row replaces Daily priorities on Today, ranked in this order:
  1. a planned study block's task
  2. overdue items
  3. the soonest deadline across Google Tasks and Canvas

  The row's **Start focus** links the session to the item. **Open** and **Complete** or **Mark Done** are secondary actions. The priorities data is kept but hidden.
- **Course display.** A five-digit code such as `12345` shows as `12-345`, unless Settings has a custom name. Each course has a stable color, always next to its label.
- **One empty state.** Today and the notch consider Google Tasks, Canvas and shown Reminders together.

### Design system

`Sources/Eave/DesignSystem.swift` defines:

- spacing, radii and Dynamic Type text roles
- the AccentColor asset as the single app accent, which follows the system accent and uses Eave teal under Multicolor
- phase, source and course colors
- a section header, a chip, and a row whose actions appear on hover or keyboard focus

See [Product and UX](experience.md#design-system-221).

### Layout

- **Chrome:**
  - The toolbar carries the page title, so in-content page titles are gone.
  - Calendar's sync status and Refresh (⌘R) moved to the toolbar.
  - **Settings → General → Show Apple Reminders** hides Reminders in the sidebar, Due Soon, the notch and capture. It's on by default only with Reminders access and at least one list read.
- **Today:**
  - **Header.** The date, a smaller greeting and one briefing line, for example "Flight in 1 h 36 m · 3 due this week · 25 min focused today". The focus total comes from today's focus history. The Command Bar button moved to the menus.
  - **Up next.** The ranked row described above.
  - **Due Soon.** Overdue, Today, Tomorrow, This week, then "N more" after about 8 rows. Past and Marked Done groups are collapsed. Rows show a course or source chip and a due time, and their actions appear on hover or focus.
  - **Right column.** Schedule with Now, Next and the timeline. Earlier events collapse, and each event shows a calendar color dot. Compact Focus and Countdowns follow.
  - **Containers.** No cards: sections are separated by spacing and type.
- **Focus page:**
  - large centered digits and a progress bar in the phase color
  - the linked task or Canvas item with its course chip
  - the round and phase
  - today's focus total and interval count
  - presets while idle
- **Notch:**
  - Progress uses the phase color, digits use a numeric transition, and the "Running" label is gone.
  - Course chips and the shared empty state match Today.
  - The surface stays black, and sizing is unchanged (ADR 0005).
- **Motion:**
  - numeric digit transitions
  - cross-faded phase colors
  - Done rows sliding out
  - animated disclosure groups

  All of it respects Reduce Motion, and nothing animates while idle.

## Verification

Automated, on this Mac (macOS 27.2.1, Xcode 27.2, Swift 6.4.2):

- `./scripts/test.sh`: **123 tests in 6 suites passed** (115 from 2.2 plus 8 new). `DeadlinePresentationTests` covers:
  - **Baseline.** Set at connect and once at the first launch for an existing connection, never moved. 2.2 data without baselines decodes and round-trips. The baseline is removed with the connection and creates no Done marks.
  - **48-hour boundary.** Timed and date-only deadlines, with Google Tasks unaffected, plus the Tomorrow, This week and Later groups.
  - **Past.** Excluded from the counted groups used by the briefing, the notch and the menu bar. Done and Undo work with Past and Overdue items.
  - **Free events.** They bound "Free until" while busy time and study gaps stay unchanged.
  - **Up next ranking.** Planned block first (and skipped once done), overdue within the window, soonest deadline, and Done, Past, resolved and undated items skipped. A mixed Google and Canvas tie resolves deterministically, and a timed Canvas deadline ranks before a date-only task on the same day.
  - **Course labels and colors.** The exact-five-ASCII-digit rule, the custom-name override, and stable FNV-1a color slots.
  - **Briefing line.** Today's focus total sums focus intervals only, within the day, and the line's format.
- `./scripts/build-development.sh Release` succeeded. Eave 2.2.1 (6) passed strict signature verification with the expected bundle identifier and team. Its signed entitlements are identical to the installed 2.2.0 copy, and the bundle contains the compiled `AccentColor` asset.
- `./scripts/build.sh` (ad-hoc) also compiles the asset catalog.

Design review and installation:

- **Design review: passed with four fixes.** The maintainer took screenshots of the signed build and a design review covered them: Today wide and narrow, Focus idle and running, Calendar, and the notch Focus and Tasks modules, in dark mode plus Today in light mode. The fixes, in one commit:
  - The Calendar toolbar sync time is sized to fit instead of clipping.
  - The empty divider at the top of the Calendar card is gone.
  - Today's study-time line under Schedule wraps.
  - Notch task and reminder rows show the same source chips as Today, on one line, so the ADR 0005 sizing is unchanged.

  After the fixes, `./scripts/test.sh` passed 123 tests in 6 suites, and the signed Release build again passed strict verification with entitlements identical to the installed copy.
- **Installation.** The installer replaced the installed copy with 2.2.1 (6). The installed executable is identical to the verified Release build and passes strict signature verification. The maintainer confirmed that Calendar looks right in the installed build.

Manual checks still open:

- **Reduce Motion.** Digits, phase colors, row removal and disclosures shouldn't animate.
- **Increase Contrast.** Chips gain a border and stronger fill, the accent uses its high-contrast variant, and row hover is stronger.
- **Keyboard-only access to Due Soon row actions.** With macOS Keyboard navigation on, Tab reaches each row's Done toggle and its hover actions (they appear when focused). VoiceOver lists the row's actions in its Actions rotor.
- **Free events live.** A free event bounds "Free until" and shows "Shows as free".
- **Canvas baseline live.** After the first launch, items from a previous term no longer show as overdue.

## Limits

- Canvas still reports no submissions. An item submitted early but missed in Canvas's view stays Overdue for 48 hours unless marked Done.
- The baseline for an existing connection is the first 2.2.1 launch, so anything due shortly before the upgrade is resolved too.
- Course colors come from a hash, so two courses can share a color. The text label keeps them apart.
- "This week" means the next 7 days, not the calendar week.
- The command bar, Calendar views and Settings layout weren't restyled. The command bar now uses the app accent.
