# On-device daily brief (Eave 2.5, Stream D)

Decision record: [ADR 0016](../adr/0016-on-device-daily-brief.md). No schema change (still v5), no third-party dependency, entitlement, permission or network use. FoundationModels is an Apple system framework, used on-device only.

## What shipped

### Daily brief

- Today shows one or two calm sentences under the greeting and date line, for example "3 h 15 min free for study today. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it."
- `DailyBrief` (`Sources/EaveDomain/DailyBrief.swift`) is pure. `DailyBrief.Facts` comes from data Today already computes:
  - free study time from today's study windows, only with complete calendar availability, rounded down to 15 minutes
  - today's planned sessions that haven't ended, and the next timed event today
  - focus today and the Focus page's daily goal
  - up to three items in Up next order, each with a sanitized title, its course code, a civil-day due phrase, "no focus yet" and minutes planned
  - the workload outlook's shortfall line
- The template picks two sentences by priority: workload shortfall, top item, reached goal, time (free and planned, or the next event), then focus progress. They are shown in a natural order. With Tasks or Canvas connected and nothing due, it says "Nothing in Tasks or Canvas is due soon." With nothing to say, the brief is hidden.
- Facts are coarse, so the brief doesn't change every minute: due phrases are civil-day phrases ("tomorrow at 11:59 PM", "Friday"), the next event is a clock time, and free time moves in 15-minute steps.

### Apple Intelligence phrasing

- `BriefWriter` is a domain protocol. `AppleIntelligenceBriefWriter` (`Sources/Eave/DailyBriefWriter.swift`) uses `SystemLanguageModel.default` and `LanguageModelSession(instructions:)` with `respond(to:options:)` at temperature 0.4 and 120 tokens at most. It uses only macOS 26 API.
- The model gets the facts plus the template as a draft to polish. Polishing a draft, with two examples in the instructions, kept the small model faithful. Writing from facts alone produced labels like "Focus today:" and made up counts.
- `DailyBrief.validated` keeps the output only when it is non-empty and at most 280 characters, with no URL, domain, email, markup or refusal, and every number in it appears in the facts or the draft. Otherwise Today keeps the template.
- `DailyBriefStore` (owned by the workspace) caches results per (day, facts). Today generates in `.task(id: facts)`, which is off the render path and reruns only when the facts change. `DailyBrief.attempt` races the writer against a 4-second timeout. A thrown error or invalid output is cached as "use the template". A timeout or unavailability isn't cached.
- The template shows at once. The model's text replaces it with a slow crossfade, or with no animation under Reduce Motion. Its tooltip says it was phrased on this Mac by Apple Intelligence.
- Nothing logs the prompt or the output.

### Settings

Settings → General → Today has **Daily brief** (on by default) and **Use Apple Intelligence for the brief** (on by default). The second toggle is disabled when the model is unavailable, and the reason shows under it: the Mac isn't eligible, Apple Intelligence is off, or the model isn't ready yet. Both are `@AppStorage` preferences (`today.brief.enabled`, `today.brief.apple-intelligence`).

### Plan My Day gaps

- **Calendar page.** Plan blocks that point at Canvas items now resolve through the Canvas snapshot and show the assignment title instead of "Planned task unavailable". The session inspector shows the course and offers Open in Canvas and Start Linked Focus (with the block's remaining length).
- **Due Soon.** Plan Study Time on a Google task or Canvas assignment row (button, menu or keyboard) opens Today's scoped Plan my day review for that item and scrolls to it. Without a free window today, or for a reminder or Canvas event, it still goes to the Calendar page.

### Review fixes

- A Canvas block's **Start linked focus** on Today uses the block's remaining length, within the timer's 1–180 minute range.
- **Add to plan** now tells three failures apart: the sessions no longer fit, the day changed, or the save failed (with the storage error).
- The Today sidebar's overdue badge is recomputed every minute, so it catches items that pass their due time.

## Sample outputs

Generated on this Mac (macOS 27.2 system model) from synthetic facts through `DailyBrief.writerPrompt` and `DailyBrief.validated`:

1. Facts: 3 h 15 min free, one 2 h session planned, Hash Table Lab (CS 210) due tomorrow at 11:59 PM with no focus yet and 2 h planned.
   - Template: "1 study session planned (2 h), and 3 h 15 min still free. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it."
   - Model: "You have 1 study session planned (2 h) and 3 h 15 min still free. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet — your plan covers 2 h of it."
2. Facts: Lab 3 (CS 210) due today at 11:59 PM with no focus yet, and about 9 h of work due by Friday with 5 h free.
   - Template: "Lab 3 is due today at 11:59 PM with no focus yet. About 9 h of work due by Fri, 5 h free — start today."
   - Model: "Lab 3 is due today at 11:59 PM with no focus yet, and about 9 h of work is due by Fri with 5 h free — start today."
3. Facts: no calendar coverage, next event Recitation at 2:30 PM, nothing due.
   - Model: "Recitation is at 2:30 PM today, and nothing in Tasks or Canvas is due soon."

Each response took 1.3–2.8 s while the test suite was building, which is inside the 4-second timeout.

## Tests

`Tests/EavePhaseZeroTests/DailyBriefTests.swift` has 20 tests:

- an empty day, with and without sources
- a typical day
- no calendar coverage
- an overloaded week
- a reached goal, goal progress, and no goal
- planned and free variants, and overdue items
- sanitizing (URLs, emails, empty course codes), the three-item cap, and the 72-hour "no focus yet" rule
- facts staying stable minute to minute
- the exact prompt
- validation: accepted and rejected text, and markup characters that come from titles
- the writer: valid text, a throwing writer, an invented number, and a timeout, with `attempt` telling a timeout from a rejection
- the cache's day and capacity bounds
- duration formatting

The full suite has 312 tests in 25 suites, and all pass. `./scripts/build.sh` succeeds with no warnings.

## Manual checks

None of these has been performed.

- **Brief.** On a normal weekday, the brief under the greeting reads calmly and matches Up next, the schedule and the strip. It stays put while you watch, rather than changing every minute.
- **Apple Intelligence.**
  - With Apple Intelligence on, the template shows first and then the rephrased text crossfades in within a few seconds. Hovering it shows the "Phrased on this Mac" tooltip.
  - With Reduce Motion on, the text swaps with no animation.
  - Turning Apple Intelligence off in System Settings, then reopening Settings → General, disables the toggle and shows the reason. Today keeps the template.
- **Settings.** Turning off Daily brief hides it. Turning off Apple Intelligence for the brief restores the template.
- **VoiceOver.** The brief is read as one text element after the date line.
- **Calendar page.** A Canvas study session shows its assignment title in Day, Week, Month and Agenda, and its inspector's Open in Canvas and Start Linked Focus work.
- **Due Soon.** Plan Study Time on a Canvas assignment row opens the scoped review on Today and scrolls to it. On a day with no free window, it opens the Calendar page.
- **Sidebar badge.** When a task passes its due time, Today's overdue badge goes up within about a minute.
