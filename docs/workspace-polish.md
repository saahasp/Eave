# Workspace polish

| Milestone | Implemented | Verification |
| --- | --- | --- |
| Shared workspace design | Common page layout, panels, headings, empty states, and item rows | Debug app built and packaged after this milestone |
| Interactive Calendar | Locale-aware month grid, date navigation, source toggles, event counts, selected-day agenda, and event details | Debug app built and packaged after this milestone |
| Organized Tasks | Search and filters, overdue and due-date groups, collapsible completed tasks, authorized inline capture, and source-scoped sync activity | Debug app built and packaged after this milestone |
| Integrated Today | Today’s agenda, combined due and overdue tasks and reminders, shared focus controls, and a preview of the next three countdowns | Debug app built and packaged after this milestone |

The combined workspace passed all 42 SwiftPM tests, including a new regression test for Calendar’s date boundaries across a daylight-saving transition. The standalone Release app built and passed strict signature verification. The Apple Development **EaveDev** build succeeded in graphical Xcode. The command-line Xcode build could not write its package caches under the managed shell.

Calendar navigation works without a Google connection. Event coverage uses the existing rolling Google snapshot, from seven days before its sync day through thirty days after it. Dates outside coverage show an explicit unavailable state. Event creation starts on the selected day. Task capture, editing, and completion use the existing collection authorization and outbox. Personal writes remain locked.

## Comprehensive redesign continuation

- Calendar milestone built with Day, Week, Month, and Agenda. Ten targeted tests passed, including overlap lanes, daylight-saving boundaries, weekly coverage reuse, recurring write restrictions, and stable create replay. The timeline distinguishes deadlines from events. Dragging or resizing a writable timed event proposes editor changes for explicit review.
- Tasks milestone built with smart views and list navigation, inspectors, inline renaming, notes, and authorized subtask creation. Eight targeted tests passed in the previous session.
- Task-linked focus and study planning built and packaged in Debug. The interrupted patch had not reached disk. Task actions are now wired from Tasks and Today. A study block opens a Calendar planning context and requires an explicit save to an authorized calendar. Focus retains the task title across pause and restoration without changing the task. Editor handoffs now wait for inspection sheets to dismiss.
- Reminders, Countdowns, and Today capture built and packaged in Debug. Reminders groups open and completed items by deadline, supports list selection and search, and gives read-only reminders a detail sheet. Countdowns adds active and completed views, categories, and direct completion or reopening in its context menu. Today offers destination-aware capture when an authorized collection is available.
- Settings and menu bar built and packaged in Debug. Settings separates General, Focus, Accounts, and Collections. Appearance and customizable presets apply across the app and menu bar. The menu bar offers direct timer starts and workspace navigation.
- Linked focus now stores the list/item identity locally and can return to the exact readable task. Study planning suggests an opening between synced timed events when the projection is recent. Seven targeted tests passed for gap selection, linked focus and preset restoration, Pomodoro transitions, timer and countdown persistence, and reminder dates.

## Signed product review

The final EaveDev build ran on the Mac. The standalone Release build passed strict signature verification. Visited Today, Calendar, Tasks, Reminders, Focus Timers, Countdowns, and all four Settings tabs. Reviewed app screenshots, switched through all Calendar modes, and opened a disposable event inspector. Confirmed the app’s Light appearance and returned it to System, which used Dark. Opened the countdown editor with its keyboard shortcut and cancelled it.

From a disposable task, opened study planning and confirmed the proposed context and a suggested gap in live Calendar data. Started a local linked timer from that task, followed the link back to the exact task, then reset the test timer. No personal external records were modified.

The review found that a deadline could appear under the all-day label, calendar timelines started too early in the day, and task workflow actions were buried in a menu. The revised signed app showed aligned calendar bands, a later starting scroll position, and direct task actions. Today folds earlier timed events into a disclosure and calls out the next event to keep due items closer to the top.

## Remaining acceptance from the redesign

See [core production readiness](production-readiness.md) for the subsequent on-device and live verification results.

- Validate the menu bar popover and its controls directly. The app-window accessibility surface did not expose the status item.
- Run a full keyboard and VoiceOver pass, verify minimum-width window resizing and long timer labels on device, and repeat Phase 1 physical, notification, and performance checks as recorded in [Phase 1](phase-1-plan.md).
- Verify live write and conflict flows only with approved disposable collections, including drag/resize, study-event save, subtask creation and notes, and Apple Reminders capture. Keep the personal write gate closed. See [Phase 3](phase-3.md).
- Moving existing Google Tasks remains outside the current queued-write contract. Focus history and statistics are not implemented.


## Git handoff

The unrelated staged `File.txt` is outside the redesign. If committing from a terminal with repository write access, explicitly scope the commit to these paths.

```sh
redesign_paths=(
  Eave.xcodeproj/project.pbxproj README.md
  Sources/Eave/{AppleReminderViews,CalendarViews,GoogleViews,GoogleWriteViews,ProductViews,ProductivityApp,ProductivityModel,WorkspaceViews}.swift
  Sources/EaveDomain/{GoogleMutation,GoogleSnapshot,Productivity}.swift
  Sources/EaveSync/{GoogleReadClient,GoogleWriteClient}.swift
  Tests/EavePhaseZeroTests/{GoogleReadTests,ProductivityTests}.swift
  docs/{architecture,experience,phase-3,workspace-polish}.md
)
git add -- "${redesign_paths[@]}"
git commit --only -m "Redesign Eave productivity workspaces" -- "${redesign_paths[@]}"
```
