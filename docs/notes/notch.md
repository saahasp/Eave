# Notch glanceability pass

This pass makes the notch quicker to read for focus timers, deadlines, the next event and the mirror. It doesn't change geometry rules, permissions, entitlements, storage or provider behavior. The pure logic is in `NotchAgenda` (EaveDomain), and `NotchGlanceTests` covers it.

## Closed tab

- **Running or paused focus.** A 2-point line in the phase color sits under the digits and shows how much of the interval has elapsed. It is drawn as an overlay, so it changes neither the tab width nor the position of the digits. It stays inside the tab's frame beside the housing, as ADR 0001 and ADR 0003 require. It changes only when the digits do (at most once a second) and never animates. Paused sessions show it dimmed. VoiceOver reads "Focus, 12:34, 50 percent complete".
- **Idle deadline signal.** When open work is overdue or due within 24 hours, the idle tab shows a dot and "2 due".
  - The dot is orange, or red once something is overdue, and the text always appears with it.
  - The count uses Today's Due Soon projection and ADR 0009 groups across Google Tasks, Canvas and shown Reminders. Canvas Past is excluded.
  - A date-only deadline is due at the end of its day.
  - The attached tab widens from 32 to 72 points only while the signal shows. "99+ due" fits at that width.
  - VoiceOver reads "2 deadlines within 24 hours, 1 overdue".
  - You can turn it off under **Settings → Notch → Compact display → Show deadlines due within 24 hours** (`notch.compactDeadlines`, on by default).
- **Priority.** The closed tab shows the first of these that applies:
  1. the completion cue
  2. a waiting completed timer
  3. the timer
  4. the opt-in calendar preview
  5. the deadline signal
  6. the ADR 0004 task badge (checkmark or J)

  Tasks due today fall inside the signal, so with the signal on, the badge shows only the known-zero checkmark or the unavailable J. **This narrows ADR 0004's idle slot.** The lead may want to amend ADR 0004, or turn the signal off by default.

## Open panel

- **Focus.**
  - The header names the phase (Focus, Short break or Long break) with its symbol in the phase color.
  - Under the progress bar, a status row shows Pomodoro round dots (filled when done, ringed when current, faint when upcoming; VoiceOver reads "Round 2 of 4"), then "Ends 3:45 PM" while running, or Paused or Waiting.
  - Running and paused sessions get explicit **Pause/Resume** (prominent, in the phase color) and **Stop** buttons, plus a menu with Skip phase, Restart phase and Restart cycle. When space is short they fall back to icon-only buttons.
  - Completed sessions keep the shared `FocusActions`.
  - Panel heights are unchanged.
- **Tasks.**
  - One list grouped **Overdue / Today / Tomorrow / This week** (`NotchAgenda.dueSections`). It replaces the separate Overdue, Due today, Canvas and Reminders blocks.
  - Rows show the title, a course, list or Reminders chip, and a due label that leaves the day to the group header: "5:00 PM", "in 25 min", "Fri 5:00 PM", "Mon", or the overdue text.
  - Up to 8 rows show, followed by "N more in Today".
  - Actions per source: Open, Start Focus, and Complete for Google Tasks (through the existing authorized queue) or Mark Done for Canvas. Reminders offer Open Reminders.
  - Capture is unchanged.
- **Calendar.**
  - A tinted **Next** summary leads the module. It shows "Starts in 25 min" (in rounded-up minutes), the title, the time range with the calendar name, and the calendar color bar.
  - It offers **Join** when the event has an HTTPS meeting link (`CalendarOccurrence.meetingURL`), and otherwise **Open** for the Google Calendar page.
  - The list below leaves out that event. List rows also gain a Join icon.

## Mirror

- **Framing controls.**
  - A segmented **Fill | Fit** picker with symbols.
  - A **Mirror** toggle with a symbol.
  - A camera menu when there is more than one camera.
  - An explicit **Turn Off**.
  - Framing and Mirror now last for the app session.
- **Camera on.** A static "Camera on" capsule with a green dot sits in the preview's top-left corner.
- **Lifecycle.** I checked every stop path.
  - Already handled: changing module, collapse, hover exit, occlusion, Space or screen changes, sleep and screen sleep, session resign, settings that hide the module, and quit (`stop()` and `drain()`).
  - **Fixed: resigning active did not stop capture.** `NSApplication.didResignActiveNotification` now stops the camera, except while the system permission prompt is up, because the prompt itself can take activation.
  - **Fixed: a stopped camera with the module still open showed a "Starting camera…" spinner forever.** It now shows "Camera is off" with **Turn On Camera**, an explicit action. Hover still never selects the camera.
  - Weather offers **Allow Location…** before macOS has asked, and **Open Location Settings…** after a denial.
- **Off the main thread.** Device discovery (`AVCaptureDevice.DiscoverySession`, `default(for:)`) used to run on the main actor. It now runs on the capture queue together with configuration, `startRunning` and `stopRunning`. The main actor only receives a Sendable `Device` list.

## "+5 min" hook

The button is present but hidden behind `// TODO(extend-focus)` in `NotchContent.swift` (`private var extendFocus: (() -> Void)? { nil }`). When `ProductivityModel.extendFocus(by:)` lands, return `{ model.extendFocus(by: 5 * 60) }`, adjusting for its parameter type. The "+5 min" button then appears beside Stop with the VoiceOver label "Add 5 minutes".

## Manual checks still open

- On the MacBook display at several scalings, check that the progress line under the digits is visible for 00:09, 59:59 and 01:00:00 and doesn't touch the housing.
- Check "2 due" and "99+ due" in the 72-point attached tab at each scaling, and on the left attachment.
- Check the detached tab on an external display with "within 24 h".
- In a Pomodoro, check that the round dots read correctly during a break, after a skip and after a long break.
- Check that **Join** opens the meeting app or browser from the nonactivating panel.
- Camera:
  - the "Camera on" capsule appears alongside the system camera indicator
  - activating Eave, then clicking another app, turns the camera off (and the green system indicator goes out)
  - the first-time permission prompt still completes while Eave is active
- VoiceOver on the closed tab, the round dots and the due rows. Reduce Motion: nothing new animates.
