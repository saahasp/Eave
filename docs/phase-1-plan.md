# Phase 1 local productivity

Phase 1 is local-first. Apple Development signing, Keychain persistence, and Git recovery were verified before Phase 1 work. The local features run without accounts or Google Cloud setup.

| Step | Implementation | Acceptance criteria |
| --- | --- | --- |
| 1. Focus state and clocks | Model idle, running, paused and completed states as domain values. Use injected clock samples and derive visible time from a deadline. Define behavior for suspend, reboot and system clock changes. | Tests cover start, pause, resume, reset, expiry, configuration bounds, simulated sleep and clock jumps. Expiry emits one semantic completion. |
| 2. Durable local state | Add a versioned SQLite schema for the current session, durable completion identity and local countdown definitions. Serialize state transitions and make storage failures visible. Keep provider records outside this schema. | Relaunch restores a running or paused timer. An expired persisted session becomes completed once. Migrations, row validation and interrupted updates pass fixture tests. |
| 3. SwiftUI cockpit and menu bar | Build Today with presets, start/pause/end controls and a compact countdown list. Drive the window and MenuBarExtra from the same observable model. Update visible timer text once per second only while useful. | Actions in either surface update both. The menu bar can start and stop focus while the window is closed. VoiceOver labels, keyboard controls and reduced motion are verified. |
| 4. Notifications and settings | Ask for notification permission on first use of a reminder option. Use a stable session identifier and reconcile scheduled notifications on pause, cancel and restart. Persist local preferences. | Denied permission leaves timers usable. Pause and cancel remove stale notifications. Smoke tests cover sleep, restart and permission changes without duplicate completion alerts. |
| 5. Release checks | Repeat native sandbox, persistence and automated checks. Profile startup, visible/hidden idle and an active timer on AC and battery. Record sample sizes and platform limitations. | Local functions pass with no account and network disabled. Use the roadmap's repeatability method, retain raw measurements, and flag regressions against the existing measured shell baseline. |

Deliver one development-signed build for a Mac smoke test. Leave Google mutation, onboarding, global hotkeys and the notch overlay for their planned phases.

## Verification

On November 29, 2026 (Eastern), the SwiftPM suite passed 17 tests on the M5 Pro Mac and the standalone arm64 Release bundle passed strict signature verification. The managed shell blocked Xcode’s dependency cache writes and direct graphical launch. The existing graphical Xcode session built and ran the Apple Development-signed **EaveDev** target.

On-device checks covered keyboard start, pause, resume, and reset, natural expiry at zero, paused recovery after quit and relaunch, starting the next Pomodoro break, and creating, editing, and deleting a disposable countdown. The accessibility tree showed labeled timer values and editor controls. The macOS notification permission for Eave was denied, and Settings reported the denial while the timer remained usable. Clock fixtures cover elapsed-time recovery across simulated sleep, same-boot relaunch, reboot fallback, and wall-clock changes.

A short AC-powered process smoke sample used the signed Debug app. During 10.02 seconds of running focus, Eave averaged 0.0619% of one core with 139.22 MiB RSS and a 55.38 MiB footprint at the end. During 10.01 seconds idle after expiry, it averaged 0.0037% with 128.81 MiB RSS and a 44.94 MiB footprint. Raw counters are in `.build/phase1-active-smoke.json` and `.build/phase1-idle-smoke.json`. These samples were collected under Xcode and did not control window occlusion.

### Closeout status

Phase 1 is implemented. The open on-device acceptance checks, comprehensive performance profiling, and remaining visual polish are deferred while Phase 2 proceeds. The final arm64 Release bundle built and passed strict signature verification. The changes in closeout were limited to presentation, window visibility and measurement readiness. The earlier 17-test result continues to cover the timer, persistence and notification-plan logic.

| Check | Evidence and status |
| --- | --- |
| Physical sleep and wake | **Open.** Clock fixtures already cover elapsed-time recovery. A physical suspend cycle is still required. |
| Menu bar sharing and digits | **Partial.** Today displayed the full `03:00:00` in the wide layout and the left-tiled stacked layout. The popover now identifies the current interval and paused or complete state. The system menu bar and popover still need direct interaction at the actual display scaling. macOS can hide the status item when the menu bar is crowded. |
| Notifications | **Open.** macOS authorization was denied during app verification. Foreground alerts now appear in Notification Center as well as banners when the system allows them. Actual delivery, cancellation and deduplication require authorization and a live test. |
| Keyboard and VoiceOver | **Partial.** Earlier keyboard shortcuts passed. Today exposed separate Focus and Countdowns groups in the accessibility tree and allowed Tab into the custom duration field. Full keyboard traversal and spoken VoiceOver output still need the system settings and an on-device pass. |
| Interface | **Checked in dark appearance.** The wide and stacked layouts, timer numerals and standard controls were visually inspected. Closeout fixed a possible stale readout after Today reopened with status-bar digits disabled. Minimum-width and alternative display checks are included below. |
| Repeatable Release measurement | **Partial.** Recovered an earlier standalone Release sample with 20 launches. Median was 197.8 ms and p95 was 220.7 ms. Over 600.07 s of visible idle it used 0.0032% of one core, 94.92 MiB RSS and 34.59 MiB footprint, with 6 package-idle wakeups and 1,559 interrupt wakeups. Power source was not captured in that run. The results are preserved locally in `.build/phase1-earlier-release.json`. The current build uses restored local state as part of its window-ready marker. Its repeat run exited before that marker in the managed session, so the earlier numbers are historical. The new attached-process sampler produced a 10-second signed Debug smoke sample on AC. Current Release launch, hidden-idle and active samples remain open on AC and battery. |

See [core production readiness](production-readiness.md) for the later signed-app timer and keyboard verification.

### On-device acceptance

1. **Sleep and wake.** Start a three-minute timer and use Apple menu → Sleep for about 30 seconds. On wake, the running timer should have lost the elapsed time. Pause it and repeat to confirm the readout holds. Run another one-minute timer and sleep past its deadline. On wake, it should show Complete once, with zero remaining.
2. **Menu bar and layout.** Close Today with **⌘W**. Open the Eave status item, start a preset, and pause it. Use **Today** in the popover. Both surfaces should show the same paused state and time. Resume from Today, then reset from the popover. Check the complete `03:00:00` readout using a 180-minute focus and watch a 60-minute timer cross from `01:00:00` to `59:59`. Check Today at minimum width, the popover and the menu bar at your display scaling. Repeat on an external display if available. With **Show remaining time in the menu bar** off, reopen Today during a running session and check that its digits keep advancing.
3. **Notifications.** In macOS **System Settings → Notifications → Eave**, enable notifications and allow banners and Notification Center. Turn off any active Focus for the test. Turn on **Focus completion notifications** in Eave Settings and confirm it reports **Allowed by macOS**. Start a one-minute focus, pause it before expiry, and wait past the original deadline. Expect no alert. Resume, quit Eave, and wait past the revised deadline. Expect exactly one **Focus complete** alert. Relaunch twice and confirm the alert count stays at one. Start and reset another one-minute timer, then wait through the deadline and expect no new alert.
4. **Keyboard and VoiceOver.** Enable **System Settings → Keyboard → Keyboard navigation**. Use Tab and Shift-Tab to move through both panels, arrow keys on the segmented controls, and Space or Return to activate controls. Open the countdown editor with **⌘⇧N** and dismiss with Escape. Turn on VoiceOver with **⌘F5**. Navigate Today, the menu popover and Settings with **Control–Option–Right Arrow**, and activate a control with **Control–Option–Space**. Check that state and remaining time are spoken on focus, changes in seconds do not interrupt speech, and every enabled action is reachable.

### Repeatable Release measurement

From a graphical Terminal, reset the timer and quit Eave before the visible-idle run. Use only one Eave instance, keep the display awake, and leave Today visible. Start on AC.

```sh
./scripts/build-development.sh Release
eave_release="$PWD/.build/xcode/Build/Products/Release/Eave.app"
caffeinate -di python3 scripts/measure.py --app "$eave_release" \
  --launches 20 --idle-seconds 600 | tee .build/phase1-visible-ac.json
```

Launch that same Release build. With an idle timer, close Today and the menu popover, then collect the hidden-idle sample. For the active sample, reopen Today, start a 15-minute focus and keep its digits visible. Run each measurement after setting up its scenario. Repeat all three on battery using distinct output filenames. Record display conditions and settings alongside the JSON. The launch time stops at the visible-window and persisted-state marker. It is a proxy for readiness.

```sh
eave_pid=$(pgrep -x Eave)
caffeinate -di python3 scripts/measure.py --pid "$eave_pid" --scenario hidden-idle \
  --idle-seconds 600 | tee .build/phase1-hidden-ac.json
caffeinate -di python3 scripts/measure.py --pid "$eave_pid" --scenario active \
  --idle-seconds 60 | tee .build/phase1-active-ac.json
```
