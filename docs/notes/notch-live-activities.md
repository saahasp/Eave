# Notch live activities (Eave 2.6)

The live activities stream of 2.6 · Notch Platform. It builds on the contract in [ADR 0017](../adr/0017-notch-platform.md).

## What shipped

### System activities

`SystemActivityProvider` (in `NotchSystemActivities.swift`) is registered in `NotchActivityRegistry.swift`. It provides:

| Activity | Priority | Width | Click opens | Inline controls |
| --- | --- | --- | --- | --- |
| Meeting starting within the lead time ("in 4 min") | critical | 112 | Calendar | Join (when the event has a meeting link), Dismiss |
| Meeting in progress ("Now" with a progress line in the calendar color) | live | 72 | Calendar | Join, Dismiss |
| Low battery at 20% (clears after 2 min) or 10% (stays until dismissed or plugged in) | critical | 112 | System | Dismiss |
| Plug-in or unplug flash, 4 s, with a bolt that bounces once | live | 72 | System | none |
| Charged to 80% or 100% (optional, 30 s) | live | 72 | System | Dismiss |
| Camera and/or microphone in use by another app | live | 32, or 72 for both | the tab | none |
| Battery percentage (optional) | ambient | 72 | System | none |
| Focus mode moon | ambient | 32 | Focus | none |

The built-in timer and deadline activities keep their 2.5 priorities and widths. The timer now also offers Pause or Resume, +5 min and Stop.

### Details

- **Meeting countdown.** The countdown reads timed events from today's and tomorrow's calendar projection through `NotchContext`. It shows the next event starting within 5, 10, 15 (the default) or 30 minutes. A coming meeting wins over the current one. Events longer than 12 hours are skipped. Join uses `CalendarOccurrence.meetingURL`, the same link detection as the Calendar module's Join. Dismissing an event hides that occurrence until Eave relaunches. The tab's once-a-minute timeline refreshes the minutes, so nothing new ticks.
- **Camera and microphone.** Only event-driven signals are used.
  - Camera: `AVCaptureDevice.isInUseByAnotherApplication`, observed with KVO on every video device from a `DiscoverySession`. Observing the session's `devices` catches cameras being connected and removed.
  - Microphone: CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` listeners on every input device, plus a `kAudioHardwarePropertyDevices` listener for device changes.
  - All of this runs on private queues. No device is opened and no permission is requested. The camera indicator is hidden while Eave's own mirror (`NotchCamera`) is starting or active.
- **Battery.** `IOPSNotificationCreateRunLoopSource` on the main run loop, so nothing polls. On a Mac without an internal battery nothing is shown. `NotchBatteryTracker` applies these rules:
  - Each low threshold alerts once per discharge. A drop past both thresholds alerts only at 10%. Plugging in re-arms both alerts.
  - The full-charge alert needs an upward crossing while plugged in. It re-arms when the Mac is unplugged.
  - The first reading never counts as a power change, but a first reading that's already low does alert.
  - Alerts are also announced to VoiceOver.
- **Focus mode.** `EaveFocusFilter` is a `SetFocusFilterIntent` named "Eave" with one parameter, "Start a focus session automatically" (off by default).
  - **Detection.** `perform()` asks `EaveFocusFilter.current`. `SetFocusFilterIntentError.notFound` means the Focus is off.
  - **Saved state.** The state is saved in `notch.activity.focusFilter.activeSince` and `notch.activity.focusFilter.startsSession`. Each time the notch starts, the state is checked against `current`.
  - **Auto-start.** The session starts only as the Focus turns on (`NotchFocusFilter.startsSession`), through `IntentContext.current()` and `model.startFocus()`, the same path as Start Focus in `EaveIntents.swift`.
  - **Xcode only.** App Intents metadata exists only in Xcode builds. An unsigned `xcodebuild` of `EaveDev` extracted `EaveFocusFilter` into `Metadata.appintents` with no warnings. SwiftPM builds have no filter, and their saved state stays off.

### Layout and transitions

- **"+N" badge.** When more activities in the shown tier (critical and live together, or ambient) exist than fit, a "+N" badge appears at the tab's outer edge. It takes 20 points, and only when the tab still attaches and stays within 228 points. Otherwise the count is dropped from view. Activities never rotate on a timer.
- **Inline controls.** Hovering an activity that has controls expands the tab into them. The other activity steps aside, and the tab grows by the controls that fit, up to 280 points and never past the widest attached width. It never narrows under the pointer.
  - **Hover preview.** While the controls show, the tab reports `holdsHover`, so the hover preview doesn't open over them.
  - **Clicks.** Clicking the activity still opens its module, pinned.
  - **Setting.** **Show controls when hovering an activity** turns all of this off and restores the 2.5 hover behavior.
- **Shorter forms.** Each activity's content tries three forms in order: its full form, then without the floating-tab detail, then its `compactTrailing` form. This keeps side-by-side activities from truncating mid-word.
  - Deadlines fall back to the count alone ("4" beside the symbol), the meeting to "4m" and the low alert to "18%".
  - An activity without a shorter form shrinks to 80% and then truncates, as in 2.5.
  - Streams sharing the tab, such as Shelf, should give their activities a `compactTrailing`.
  - The gallery's `notch-compact` surface is a fixed 112 points. Render pairs at their strip width (144 for two short activities), or they're squeezed.
- **Transitions.** Activities and controls change with `blurReplace` and a 0.25 s smooth animation. Under Reduce Motion or with **Animate changes** off, they change immediately. Two activities are separated by a hairline.
- **Accessibility.**
  - VoiceOver gets each activity's controls as named actions, so nothing needs hover.
  - Increase Contrast outlines the controls.
  - The display clock still ticks only while the timer digits are displayed, including in the hover state.

### Contract changes (NotchActivities.swift, all additive)

- `NotchActivity.actions: [NotchActivity.Action]`, defaulted in the initializer. `Action` has an id, title, symbol, optional label, `prominent` and a `@MainActor @Sendable` `perform`. `.dismiss(_:perform:)` is a helper.
- `NotchActivity.compactTrailing`, a shorter trailing form, defaulted to nil.
- `NotchCompactStrip.holdsHover`, defaulted to false.
- `NotchActivityCenter.notchDidStart()` and `notchDidStop()` forward to providers that also conform to `NotchService`, including providers registered after the start.
- In `EaveDomain`: `Selection.overflow` and `showsOverflow`, `overflowBadgeWidth`, `ControlWidth`, `maximumHoverWidth` and `hover(_:controls:maximumWidth:)`.

### Settings

**Compact display** gains **Show controls when hovering an activity**. A new **Live activities** section holds:

- the meeting countdown and its lead time
- camera and microphone
- the plug-in flash
- the low-battery alerts
- the full-charge alert and its threshold
- the battery percentage
- the Focus moon, with setup steps and the filter's current state

A **Priorities** section explains the order. The keys are `notch.activity.<name>`.

## Tests

`Tests/EavePhaseZeroTests/NotchLiveActivitiesTests.swift`:

- `NotchLiveActivitiesLayoutTests`: the overflow badge, its room and when it's dropped; ambient work isn't counted; no badge on the cue or idle tab; the hover controls that fit.
- `NotchMeetingCountdownTests`: minutes rounded up, the configurable lead, "Now" with progress, a coming meeting winning over the current one, tie-breaks, dismissed events and 12-hour events.
- `NotchBatteryTrackerTests`: power changes, each low threshold once per discharge, critical-only on a big drop, the full-charge crossing and its re-arm, symbols and spoken text.
- `NotchFocusFilterTests`: a session starts only as the filter turns on.

The existing `NotchActivityLayoutTests`, including the 2.5 closed-tab check, still pass. `./scripts/test.sh` passes (345 tests), and `./scripts/build.sh` builds with no warnings.

I checked the surfaces visually with temporary render gallery surfaces, since reverted:

- a low-battery alert beside the timer
- an alert, camera and microphone, and "+1"
- the timer's hover controls
- an alert's Dismiss
- the Focus moon beside "4 due"
- the microphone beside the timer
- the meeting at "in 4 min" and at "Now"
- Join

## Surfaces for the coordinator to add to the render gallery

Build a `NotchController.preview(... module: nil, attachment: .right)`. Find its `SystemActivityProvider` in `controller.activities.providers`, call `preview(camera:microphone:battery:alert:focus:at:)`, and render `NotchCompactTab(controller:google:hovered:)` on black. Pass `hovered` a key such as `"eave.timer/digits"` to show the inline controls. Suggested surfaces:

- `notch-activity-pair` (224 pt, running timer, low alert at 18%)
- `notch-activity-overflow` (204 pt, camera, microphone and a 9% alert)
- `notch-activity-hover-timer` (190 pt)
- `notch-activity-hover-alert` (138 pt)
- `notch-activity-ambient` (104 pt, idle with `focus: true`)
- `notch-activity-meeting`, rendered with `EAVE_GALLERY_NOW="2026-10-12 12:56:00"`

## Manual checks

- **Hover controls.** With the timer running, hover the tab: Pause, +5 min and Stop appear, and the Focus panel doesn't open over them. Click the digits to open Focus. Turn off **Show controls when hovering an activity**, and hovering opens the panel as in 2.5.
- **Meeting.** Within 15 minutes of a Google Meet event, the tab reads "in N min". Hovering shows Join, and Join opens the meeting. During the event the tab reads "Now" with progress. Dismiss hides it.
- **Microphone, sandboxed.** In the signed build, start a call or a Voice Memos recording. The microphone indicator should appear. This confirms CoreAudio reads work without the audio-input entitlement.
- **Camera, sandboxed.** Start FaceTime or Photo Booth. The camera indicator should appear without any permission prompt. Open the Eave Camera module and confirm the indicator doesn't count the mirror.
- **Power.** Plug in and unplug: the flash should last about 4 s. Turn on **Alert when charged** and watch for the 80% crossing.
- **Low battery.** The low alerts can only be checked on a real discharge, at 20% and then 10%. Listen for the VoiceOver announcement.
- **Focus filter.** In System Settings → Focus → (a Focus) → Add Filter → Eave, turn the Focus on. The moon should appear, and Settings → Notch should show the filter as "On". Turn it off. Try "Start a focus session automatically". Also quit Eave during a Focus, end the Focus, and relaunch: the moon should be gone.
- **VoiceOver.** Hear each activity, use the Actions rotor on the timer (Pause and so on), and hear the "+N" badge.
- **Reduce Motion.** Activity changes, the hover expansion and the bolt bounce should all be immediate or still.

## Risks and open points

- **Notch.swift edits.** There are three one-line edits in the shell stream's file: `activities.notchDidStart()` and `activities.notchDidStop()` beside the service loops, and `!self.compactStrip.holdsHover` in the hover dwell guard. They may conflict with the shell stream's changes there.
- **Focus filter calls.** Apple doesn't document exactly what `perform()` receives when a Focus turns off. An error from `current` other than `notFound` is treated as "on", and the next notch start corrects it.
- **Hover-to-open change.** With hover controls on, hovering an activity that has controls (always the timer) no longer opens its module by hover. A click does.
