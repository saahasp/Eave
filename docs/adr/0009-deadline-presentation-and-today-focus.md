# 0009 · Deadline presentation and Today focus

Accepted December 14, 2026. Up next ranking amended by [0014](0014-plan-my-day.md). Amends [0008](0008-canvas-calendar-feed.md) for the Canvas past-due policy and [0006](0006-daily-intelligence.md) for Now and Next and the Today priorities.

## Context

Eave 2.2 treated every past Canvas deadline as overdue. The feed carries no submission status, so a previous term's submitted assignments all showed as overdue in Today, the notch and the menu bar. Now said "Free until 10:00 PM" while a flight marked *free* in Google Calendar was 90 minutes away. The manual Daily priorities card was rarely filled in, while Up next already had enough data to choose on its own. Course codes such as `12345` were hard to read.

## Decision

### 1. Canvas past-due policy (amends 0008)

- **Baseline.** `CanvasPreferences` keeps a baseline timestamp per Canvas connection UUID in the productivity snapshot. An item whose deadline moment is before the baseline is *resolved*: it leaves due work without creating Done marks. A date-only deadline's moment is the end of its civil day, and a timed deadline's moment is its instant.
  - A new connection receives its baseline when it first connects.
  - For a connection that already exists when 2.2.1 first runs, Eave sets the baseline once, at that first launch. It is never moved later. This resolves everything that was due before the upgrade, including last semester's items.
  - Disconnecting removes the baseline with the connection's Done marks.
- **Overdue window.** After the baseline, a missed Canvas item stays in **Overdue** for 48 hours. After that it moves to a collapsed **Past** group in Due Soon, where it can still be opened, focused or marked Done. Past items are not counted in the briefing, the notch, the menu bar or Up next.
- Done marks and Undo are unchanged. An undone item returns to whichever group its deadline places it in.
- Google Tasks keep their current overdue behavior, because Google has a real completion state.

The snapshot decoder accepts 2.2 data without baselines, so this needs no schema change. `DueWork.group(for:baseline:now:calendar:)` applies the policy and is shared by every surface.

### 2. Now and Next with free events (amends 0006)

A free (Google `transparent`) event still leaves study availability open, so busy time, gaps and study windows are unchanged. Now and Next treat any timed event as a commitment, though: Now's "Free until" stops at the next timed event of either kind (`DailyAvailability.freeUntil`), and Next shows it. Today labels such events "Shows as free".

### 3. Up next replaces Daily priorities on Today (amends 0006)

Today shows one automatically ranked **Up next** row (`UpNext.rank`):

1. the task of an open planned study block that is in progress or still ahead today
2. open Google Tasks and Canvas items, with overdue items first (Canvas only within its 48-hour window), then by soonest deadline using the due-work order (civil day, then timed before date-only, then title, then Google before Canvas, then identity)

Done, completed, pending-completion, resolved and Past items are skipped. Undated tasks are not ranked. The briefing's suggestion uses the same ranking.

The priorities card is **hidden, not removed**. The `dailyPlans` model, its priorities, persistence, carryover and tests are untouched, and no data is migrated or deleted. A later release can bring priorities back, or remove them with a migration.

### 4. Course display

`CourseDisplay.label` shows a custom name when Settings has one. Otherwise a code of exactly five ASCII digits displays as `XX-XXX` (`12345` shows as `12-345`), and any other code is unchanged. `CourseDisplay.colorSlot` maps the raw code, not the display name, through FNV-1a to one of eight palette slots. A course keeps its color across launches and renames. Colors always appear next to the text label, never alone.

### 5. Empty states

Every empty state considers all enabled sources together: Google Tasks, Canvas and Apple Reminders when shown.

## Alternatives and consequences

- Resolving past items with a Done mark for each would bloat the snapshot, interact with pruning and make Undo ambiguous. A single timestamp is cheap and reversible: deleting the baseline restores the 2.2 behavior.
- A fixed calendar cut-off, such as the start of a term, needs term data Eave doesn't have.
- With a per-item 48-hour window, a late submission still shows briefly, and anything older stays one click away in Past.
- Making free events busy would hide real study time behind flights and reminders.
- Hash-based colors can collide between two courses. The text label keeps them distinguishable.
