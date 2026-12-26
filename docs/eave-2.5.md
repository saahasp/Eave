# Eave 2.5 · Plan Ahead

Eave 2.5 turns Today from a place you read into one that proposes what to do. It plans your free study time around your deadlines, warns you when a week is overcommitted, and opens with a short brief. You can have the brief phrased on this Mac by Apple Intelligence. Eave also stays current while you work from the notch and menu bar, and the notch, menu bar, command bar, Calendar and Countdowns move to Liquid Glass. Schema stays v5. There are no new third-party dependencies, entitlements or permissions, and nothing leaves the Mac. Detailed records for each workstream are in [docs/notes](notes/).

## What's new

### Plan my day ([ADR 0014](adr/0014-plan-my-day.md))

- **Plan my day** proposes study sessions for today's free time, in Up next order. Each session has a reason, like "Due tomorrow 11:59 PM · No focus yet · About 2 h of work". Pick the sessions you want and choose **Add N to plan**. Sessions are saved to your local plan only, never to Google Calendar or Canvas.
- **How sessions are sized:**
  - 25 to 90 minutes, starting on 5-minute marks, with 10-minute breaks
  - never over an event, outside study hours or past a deadline
  - overdue work comes first
  - short work isn't split when a later window fits it whole
- **Estimates** come from your focus history: the average per assignment in the course over the last 180 days, otherwise 60 minutes.
- **Canvas assignments can be planned,** on Today and on the Calendar page. Saved 2.4 plans load unchanged.
- **Workload outlook:** each week-strip day shows estimated work against free time ("2 of 8 h"). When work outruns time, one line says so: "About 9 h of work due by Fri, 6 h free — start today." Days without complete calendar data show no number.
- **"No focus yet":** work due within 72 hours that you haven't started ranks first within its day, in Up next, the notch suggestion and the Next Deadline action.
- **Smart focus length:** Start focus offers a length that ends before your next event ("45 min fits before 3:00 PM Lecture"), for Google tasks and Canvas assignments.
- **Today hierarchy:** Up next is now the largest element, and its only visible button is Start focus. Open, Complete and Plan are in its menu.

### Daily brief ([ADR 0016](adr/0016-on-device-daily-brief.md))

A sentence or two under the greeting, such as "1 study session planned (1 h), and about 7 h still free. Return library books is overdue with no focus yet."

- The default text is a deterministic template built from what Today already shows.
- With **Use Apple Intelligence for the brief** on, Apple's on-device model rephrases it in the background. Eave discards the rephrasing and keeps the template if it is longer than 280 characters, contains a link, or contains a number that isn't in the facts.
- The model gets only titles, course codes, times and durations, never notes, links or IDs. Nothing is logged or sent off the Mac.
- Both options are in **Settings → General**.

### Always current ([ADR 0015](adr/0015-background-refresh.md))

- Google refreshes every 10 minutes while Eave is frontmost and every 30 minutes in the background (30 and 60 in Low Power Mode). Canvas stays hourly. Launch and wake refresh whatever is due, so the notch and menu bar stay accurate without opening the window.
- The Google outbox retries in the background, with every authorization and conditional-write check unchanged.
- The morning summary now includes free study time. Before, a freshness check against the future fire time always failed.
- One `RefreshScheduler` with an injected clock replaces three hand-rolled loops. Each timer is one-shot with tolerance and no repeating ticks.
- Activation reconciles at most once a minute. Wake, clock and time-zone changes always reconcile.
- Music automation runs on its own queue instead of blocking the shared thread pool.

### Liquid Glass and polish

- **Notch:**
  - The detached panel and module strip use Liquid Glass, and the selection morphs between modules.
  - The reveal runs on the display link with a spring.
  - The display clock ticks only when digits are visible.
  - The closed tab redraws only its digits.
- **Command bar:** glass, design tokens and Dynamic Type.
- **Menu bar:** glass buttons, no height jump on open, overdue marked with a symbol.
- **Calendar:**
  - Events move and resize live in 15-minute steps, with VoiceOver actions. Writes still go through the draft sheet.
  - The ⌘←, ⌘→, ⌘T and ⌃⌘1–4 shortcuts are real View menu commands.
- **Countdowns:** cardless rows and chip badges.
- **Sidebar:** an overdue badge on Today and a timer indicator on Focus Timers.
- **Insights:** hover for exact minutes, a bold "Today" label, and round axis ticks.
- **Consistency:** durations read "h" and "min" everywhere, Today shows one free-time figure, and long course chips truncate instead of covering titles or due times.

### Render gallery (developer)

`scripts/render-gallery.sh [output-dir]` renders 16 surfaces in light and dark mode into PNGs, using synthetic data and a fixed clock. It needs no Screen Recording permission. It runs a separately identified, unsandboxed copy of the ad-hoc build, so it never touches the real app's container, defaults or Keychain. Liquid Glass doesn't capture offscreen, so the notch and command bar draw a solid background there, and some glass buttons and the selected Settings tab render imperfectly.

## Verification

| Check | Result |
| --- | --- |
| `./scripts/test.sh` | 315 tests in 25 suites passed (254 in 2.4.0) |
| `./scripts/build.sh` | Succeeded with no warnings on Swift 6.4 |
| `./scripts/build-development.sh Release` | Succeeded with no warnings after signing into Xcode. 2.5.0 (10), strict signature verification passed, the expected team and bundle identifier, and `Metadata.appintents` is in the bundle |
| Install the signed build | Installed 2.5.0 (10) on December 23, 2026 after a graceful quit. The executable hash matches the build, strict verification passed, and the app relaunched with no error or fault logs. A minute after launch it used 0.0% CPU and about 211 MB resident memory, above the 150 MB budget. The new provisioning profile expires December 30, 2026 |
| Visual review | Every surface was rendered and inspected in light and dark. That review found and fixed overlapping notch text, truncated menu bar controls and due times, three conflicting free-time figures on Today, mixed duration units, odd session start times, overdue work missing from plans, over-split sessions, a double plus on +5 min, and uneven chart ticks |
| Independent review | A read-only review of the integrated diff found no important bugs. Its six minor findings were fixed: shared "has focus" rule, Next Deadline ranking, Canvas block length, the plan save message, the stale overdue badge, and a full history rescan on every save |
| On-device model | Apple Intelligence is available on this Mac. Rephrasing synthetic facts took about 1.3–2.8 s |

## Manual checks

None of these has been performed. Each stream note lists its own in detail:

- [Plan My Day](notes/plan-my-day.md): the review flow, keyboard and VoiceOver, smart length, outlook numbers against a real week.
- [Daily brief](notes/daily-brief.md): the crossfade, Reduce Motion, the Apple Intelligence-off reason, Canvas sessions on the Calendar page.
- [Background refresh](notes/background-refresh.md): a phone-completed task leaves the notch within about 30 minutes in the background, Low Power Mode cadence, morning free time, idle energy in Activity Monitor.
- [Glass and polish](notes/glass-polish.md): notch reveal feel at 120 Hz, glass under Increase Contrast and Reduce Transparency, Calendar drag, View menu shortcuts.

## Decisions

- **Downgrade:** after a Canvas session is saved to a plan, 2.4 can't read the plan and reports a storage error. Downgrading isn't supported.
- **Background wakeups:** about three an hour with one Google account and Canvas, all with timer tolerance. This trades a little idle energy for an accurate notch and menu bar.
- **Brief and Up next:** the brief names the most urgent deadline, while Up next prefers the work you planned. They can name different items on purpose.
