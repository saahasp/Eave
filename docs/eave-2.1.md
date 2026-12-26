# Eave 2.1 · Daily Intelligence

## Today

The signed app greets the current Mac user and summarizes due work and credible study time from the enabled sources. Now and Next show commitment times, locations and available meeting links. Daily priorities hold up to three existing Google Tasks, with reordering, direct completion where authorized, removal and linked focus. A new day starts with a fresh plan and can bring forward unfinished tasks from the most recent saved day. Task references include the original Google connection.

The timeline uses the Mac’s civil day, shows all-day and timed events, highlights overlaps, and offers remaining gaps between 8 AM and 10 PM when enabled calendar coverage is fresh. Blocking all-day events occupy the civil day. Events marked free remain visible and leave availability open. Study sessions are local, take at least 15 minutes and are rechecked against the latest visible calendar data and saved sessions on commit. Calendar changes can flag an existing local session as overlapping. Today keeps due work, countdowns, capture, focus and full-workspace routes accessible.

## Command bar and capture

Open the floating panel with **Control–Option–Space**, **Workspace → Command Bar**, or the menu bar’s **More** menu. **Settings → General** offers two alternate combinations and Off. Use the arrow keys to move through ranked results, Return to execute or review, and Escape to go back or close. The launcher searches enabled task lists and synced events, provides agenda and due previews, and shares the active Focus and Pomodoro timer. The next-class query recognizes course codes and common class terms in event titles.

English capture understands relative days, weekdays, ISO dates, named months, times, and focus lengths in minutes or hours. Weekdays resolve to their next occurrence, and a month and day without a year resolves to its next valid occurrence. Review the title and timing and select an authorized destination before saving. Google Tasks capture uses the durable sync queue and offers an explicit choice to put a requested time into notes or use the date alone. Apple Reminders preserves a precise deadline when available. Eave stores countdowns and focus locally. Recents contain command IDs and exclude captured text.

## Verification

- All 82 SwiftPM tests passed. The five Daily Intelligence tests cover persistence and rollover, account-scoped carryover, busy interval union, overlapping study blocks, all-day events, capture interpretation, ambiguous inputs and linked focus. Existing suites exercised the offline outbox, authorization gates, timer recovery and notch geometry. Live network interruption and replay were outside this run.
- The signed app synced one synthetic task through the existing Google queue in the approved Eave Test list. Its priority and local study session survived a relaunch. Started linked focus from the plan, paused and resumed through the command bar, and reset the timer. Completed the test task, then removed its local priority and block. The timed task review showed the parsed date and time and required an explicit choice for Google Tasks.
- The installed app created one synthetic timed reminder in the approved Eave Test Reminders list. Today showed the exact deadline and moved it out of due work after completion. Both test records remain completed in their test lists.
- Inspected wide and left-tiled Today and the floating panel in the running signed app. The panel also opened through Workspace with the main window closed. Verified initial search focus, arrow selection, Return execution and Escape dismissal. Settings showed the default global shortcut without a registration error. The automated key attempt from Finder did not open the panel, so physical cross-app activation and restoration of the previously active app remain unverified.
- Xcode built EaveDev Release 2.1.0 (3). Strict development signature validation passed and the signing leaf and signed entitlements matched the previous installed bundle. The existing installer replaced the installed copy. The installed executable matched the verified Release and opened to Today with the existing connections.

## Limits and follow-up

Study hours are currently fixed. Calendar coverage is based on synced enabled sources. Today looks up to seven days ahead for Next and the command bar searches the synced event cache. Local capture does not infer arbitrary language, recurrence, or a date for an unrecognized phrase. Near-term follow-up includes configurable study hours, broader class recognition, and manual checks in full-screen Spaces and with spoken VoiceOver.

See [ADR 0006](adr/0006-daily-intelligence.md) and the [Google Calendar event field reference](https://developers.google.com/workspace/calendar/api/v3/reference/events).
