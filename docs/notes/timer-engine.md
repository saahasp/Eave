# Timer engine stream

Session extension, session intent and Focus page polish. The decision record is [ADR 0012](../adr/0012-session-extension.md).

## What changed

### Domain (`Sources/EaveDomain/Productivity.swift`, `FocusHistory.swift`)

- `FocusTimer.extend(by:at:)` adds seconds to the current running or paused interval. Running intervals get a fresh anchor with the later absolute deadline. Paused intervals add to the persisted remainder. `duration` grows with it, so history's planned length is honest. Refused while idle or completed, after the deadline has passed, and above 180 minutes (`maximumIntervalSeconds`).
- `FocusTimer.canExtend`, `extensionMinutes` (`[1, 5, 10]`) and `defaultExtensionMinutes` (5).
- `FocusTimer.completedFocusRounds` for the Pomodoro round dots. Skipped or manually finished focus doesn't fill a dot.
- `FocusHistoryEntry.plannedSeconds` is documented as including extensions. History derivation is unchanged: it already reads `duration`.
- No snapshot fields were added, so the encoding is identical to 2.3.0.

### Model (`Sources/Eave/ProductivityModel.swift`)

- `extendFocus(by minutes: Int = 5)`: the shared entry point for the menu bar and notch engineers. It commits through the same serialized `applyChange`, which reschedules the expiry alarm, display clock and Focus notifications on any timer change.
- `canExtendFocus` for enabling controls.
- `focusEndDate`: the running interval's end from the persisted deadline, for "Ends at".
- `startFocus(minutes:objective:)` (the objective is optional and defaults to nil) and `startPomodoro(objective:)` for session intent.

### Focus page and actions (`Sources/Eave/ProductViews.swift`)

- A progress ring around the digits, which shrink from 96 to 72 pt to fit inside it. The ring follows the model's display clock, which ticks at most once a second and only while a timer surface is visible (`TodayWindowVisibility`). The trim animates for 0.3 s and doesn't animate under Reduce Motion. Increase Contrast raises the opacity of the track. VoiceOver reads it as "Session progress, N percent" and it is hidden while idle.
- "Ends at 3:45 PM" inside the ring while running, and "Paused" while paused.
- Pomodoro round dots with "Round 2 of 4" below the ring. Finished focus is filled and the current round is outlined. VoiceOver reads it as one element with the finished count. The interval name moved into the headline, so the old "Round x of y · interval" line was removed.
- Idle: the "What are you working on?" field (optional, 160 characters, Return starts) above the presets for both modes. It's cleared after starting. The objective then shows under the ring, where the linked title already appeared.
- `FocusActions`, large: Pause/Resume, **+5 min** (a split button with a menu for 1, 5 and 10), Skip (Pomodoro), Stop, and More (Restart phase, Restart cycle). Restart moved into More to keep the row on one line in the 560 pt column.
- `FocusActions`, compact (Today, notch, menu bar): the Session menu gains an **Add time** section. This also exposes extension in the notch and menu bar without editing their files. The owners of those surfaces may want to know.

### Keyboard paths

| Control | Path |
| --- | --- |
| Start, Pause, Resume, Done, Start next | ⌘↩ (existing) |
| Add 5 minutes | ⇧⌘= in the Focus menu (new, app-wide) and the command bar's **Add 5 Minutes** |
| Skip (Pomodoro, Focus page) | ⇧⌘→ |
| Stop (Focus page) | ⌘. |
| Other lengths, Restart phase or cycle | Tab to the +5 min or More menu, then Space and the arrow keys |
| Mode, presets, custom duration, intent | Tab (segmented pickers take the arrow keys; Return in the intent field starts) |

The Focus page shortcuts exist only while its large `FocusActions` is on screen. Checked against `CalendarKeyCommand` at 2.3.1 (ba451ea): Calendar binds ⌘←, ⌘→, ⌘T and ⌃⌘1–4, and its reserved list holds ⌘1–6, ⇧⌘F, ⇧⌘P, ⇧⌘Space, ⌃⌥Space, ⌘N, ⇧⌘N, ⌘R and the standard menus. ⇧⌘=, ⇧⌘→ and ⌘. are all free. Calendar's shortcuts and the Focus page's exist on different pages. Because ⇧⌘= is app-wide (Focus menu), it was added to `CalendarKeyCommand.reserved`, and the existing disjointness test now covers it.

### Command bar (`Sources/Eave/CommandBarView.swift`)

- A new `.extend` command, **Add 5 Minutes**, listed only while `canExtendFocus`. While a timer is active it is featured after Pause/Resume. Aliases: "add 5 minutes", "extend timer", "more time" and others. The summary shows "Focus ends at …".

## Hierarchy audit (Focus page)

- Idle: mode picker, then the ring (track only) with the digits, then intent, preset and Start. The digits are the only large element. The intent field is body text and centered, so it doesn't compete with them.
- Running: phase headline in the phase color, then the ring and digits with "Ends at" in secondary, then the objective (title role), then the round dots and "Next" line (secondary), then actions, then today's totals (secondary). Previously the round and phase repeated in both the header and the readout. Now each appears once.
- Every color signal is paired with text: the phase name, "Round x of y" and the ring's percentage value.
- The tokens are `JSpace`, `JFont`, `JColor.focus` and phase colors, with `JMotion` for the color crossfade. The timer digits are the only fixed size.

## Hub-file edits

- `Sources/Eave/ProductivityApp.swift` lines 58–60: an **Add 5 Minutes** item at ⇧⌘= in the existing Focus `CommandMenu`, after Pause/Resume.
- `Sources/Eave/ProductivityModel.swift` lines 170–190 and 228: the timer API only (`startFocus(minutes:objective:)`, `extendFocus(by:)`, `canExtendFocus`, `focusEndDate` and `startPomodoro(objective:)`).
- `docs/adr/README.md` line 15: an index row for 0012.
- `Sources/EaveDomain/CalendarPresentation.swift` line 240 (the `CalendarKeyCommand.reserved` set): ⇧⌘= added.

## Tests

`Tests/EavePhaseZeroTests/FocusExtensionTests.swift` has 8 tests:

- extending a running timer: the absolute deadline moves, the session is kept, the reboot path uses the wall deadline, and the snapshot validates
- extending a paused timer: the remainder grows, active time is unchanged and the deadline after resume is correct
- the cap, invalid amounts, idle and completed timers, and an already passed deadline completing instead of reopening
- extension across a Pomodoro boundary: only the current interval changes, the next break and focus keep their cycle lengths, and the break starts at the extended deadline
- round dot counting
- history after extension: no row from the extension itself, a manual finish records an extended plan of 1 860 s with 1 000 s active, an elapsed extended interval records full active time and the extended end, and the SQLite round trip
- notification plan identity: the same identifier with the delay plus 300 s, and Pomodoro successors keep their identifiers and shift
- decoding old snapshots: literal 2.3.0 paused-Pomodoro and 2.1.0-shape running-focus payloads decode, validate and extend, and the encoded keys are unchanged

Runs: `./scripts/swift-local.sh test --filter FocusExtensionTests` (8 passed), `./scripts/test.sh` (181 tests passed) and `./scripts/build.sh` (no warnings).

## Manual checks outstanding

- Press ⇧⌘= on the actual keyboard layout. On US layouts the keystroke produces "+", so confirm AppKit matches the "=" plus Shift equivalent. If it doesn't, the fallback is `KeyEquivalent("+")` with ⌘ only.
- Extend a running focus with notifications on, then let it end. Confirm exactly one banner and one sound at the new time, and none at the original time. Repeat with Eave quit after extending.
- Extend a paused interval, resume, and check the notch and menu bar readouts and the "Ends at" text.
- Using only the keyboard (with Keyboard navigation on), reach every Focus page control: the mode picker, intent, presets, custom stepper, Start, +5 min and its menu, Skip, Stop and More.
- Check VoiceOver on the ring ("Session progress"), the round dots and the "+5 min" split button (label "Add 5 minutes", hint "Opens other lengths").
- Visual check of the ring with 01:00:00-style digits, in a narrow window (minimum 560 pt), under Increase Contrast and with Reduce Motion on.
