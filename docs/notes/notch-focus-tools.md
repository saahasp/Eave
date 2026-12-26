# Notch focus tools (Eave 2.6)

The Focus tools stream for 2.6 · Notch Platform ([ADR 0017](../adr/0017-notch-platform.md)). The files are `Sources/Eave/NotchFocusModule.swift`, `Sources/Eave/FocusTools.swift`, `Sources/EaveDomain/NotchFocusTools.swift` and `Tests/EavePhaseZeroTests/NotchFocusToolsTests.swift`.

## What shipped

### Focus module

- **Duration slider.** It runs from 5 to 180 minutes in 5-minute steps and sits under the preset chips. The chips still start a quick timer in one click. **Focus** starts `startFocus(minutes:)` at the slider's length. While a session runs, **New timer…** goes through the existing replace-or-keep confirmation. **Pomodoro** starts a cycle.
  - The slider follows the saved focus and Pomodoro lengths until it's moved.
  - Once it's moved, **Pomodoro** first saves that length as the Pomodoro focus length with `setSetting(\.pomodoroFocusMinutes, …)`, through the model's serialized queue, so Settings and the cycle agree.
  - Arrow keys and the VoiceOver adjust action move it one step. It snaps in its binding rather than with `step:`, which would draw 36 tick marks.
- **Insights row.** It shows while the timer is idle or waiting: seven bars for this calendar week, the streak, and today against the daily goal, or "N min today" when no goal is set.
  - Today's bar is in the focus color with a dot under it, so it isn't marked by color alone. Days that met the goal are orange, and future days are faint stubs.
  - It loads from one history read (the streak's year joined with the week) through `FocusAnalytics.report` and `.streak`. It loads when the module appears, and again only when today's total, the goal, the history count or the day changes. Nothing polls.
  - The result is cached on the service, so reopening the notch doesn't read history again.
- The existing session controls, the "Ready to focus" text and the study-gap suggestion are unchanged.
- The header gains a cup button for keep-awake and a stopwatch button for switching tools. Right-clicking the module shows the keep-awake menu.

### Stopwatch

- It's a count-up stopwatch with Start, Pause, Resume, Lap (up to 99) and Reset. Reset is disabled while it runs. It's separate from `FocusTimer` and doesn't touch the timer domain.
- **Absolute anchors.** It saves accumulated time, the running segment's wall time, monotonic time and boot ID, and the lap totals as JSON under `notch.focusTools.stopwatch`. It saves only when an action happens, never on a tick.
  - On the same boot it measures with `mach_continuous_time`, so clock and time zone changes don't move it, and it keeps counting through sleep.
  - After a restart it falls back to wall time, clamped at zero. Accumulated time never decreases.
- **Ticking.** The module's tenths tick through `TimelineView(.animation(minimumInterval: 0.1, paused: !running))`. The closed tab's digits tick once a second, aligned to whole elapsed seconds. Both tick only while their view is on screen.
- **Closed tab.** `FocusToolsActivityProvider` (`eave.focusTools`) shows a `live`, 112-point activity with the stopwatch symbol and live digits while it runs. Clicking it opens Focus. The module opens on the stopwatch when the stopwatch runs and the timer is idle.

### Keep awake

- It uses `IOPMAssertionCreateWithName` with `kIOPMAssertionTypePreventUserIdleDisplaySleep`. **Let the display sleep while keeping awake** switches it to `kIOPMAssertionTypePreventUserIdleSystemSleep`. These are public IOKit APIs and need no entitlement.
- **Modes.**
  - Indefinitely.
  - For 15 min, 1 h or 2 h.
  - A custom duration (1 min to 24 h), or until a time. A time that has already passed today means tomorrow.
  - Automatically during focus sessions. This setting is off by default.
- **Automatic mode.** It holds while the timer is running, during focus or a Pomodoro break, and releases when the timer pauses, completes or stops. A manual session takes precedence over it.
- **Release.** The assertion is released on Stop, when the session expires, and in `notchDidStop()` at quit. macOS also drops it when the process exits.
  - Expiry is a single `Task.sleep` on the continuous clock with 1 s tolerance. It's re-checked on wake and on a system clock change. There's no polling.
- **Closed tab.** A manual session shows an ambient 32-point cup activity whose `expires` is the session's end. Ambient activities never share the tab with live ones, so the cup hides while the timer or stopwatch digits show.
- **Controls.** They're in the module's cup menu, the right-click menu and Settings → Notch → Focus tools. The custom editor replaces the module's control column.

### Focus automations

- **Settings.** **Run Shortcuts when focus starts and ends** is off by default. Each event takes a shortcut name, either typed or picked from `shortcuts list` when that's available.
- **Transitions.** `FocusTools` watches `hasRestoredLocalState`, the timer's phase and interval with `withObservationTracking`, re-armed after each change. It doesn't edit the model.
  - `FocusAutomationTracker` counts focus as in progress while a focus interval runs or is paused. **Start** fires when focus begins. **End** fires when it completes, stops, is skipped, or turns straight into a break.
  - Pausing, resuming, replacing or restarting a focus interval doesn't fire. A break that starts after a completed focus doesn't fire the end shortcut again.
  - The in-focus state is saved under `notch.focusTools.automationInFocus`. A focus that ended while Eave was closed still runs its end shortcut at the next launch. The first launch only records a baseline.
- **Running shortcuts.** The first run probes `/usr/bin/shortcuts list` once through `Process`.
  - If the probe succeeds, every run uses `shortcuts run <name>`. A failed run stays failed and is never retried through the URL, so a shortcut can't run twice.
  - If the probe fails or times out after 10 s, which is expected under App Sandbox, every run opens `shortcuts://run-shortcut?name=…` with `NSWorkspace.OpenConfiguration.activates = false`.
  - Runs are serialized in transition order. Failures are silent. The latest result shows as a status line in Settings and is never logged.
- **URL fallback.** It launches the Shortcuts app in the background if it isn't running. Whether macOS keeps the Shortcuts window from coming forward is a manual check.

### Notifications during focus

- Eave's own nudges already wait while focus runs. `NudgeCoordinator` passes `focusRunningUntil` to the planner, which moves each nudge past the end of the running focus interval (ADR 0010).
- Focus alerts aren't delayed.
- To silence macOS notifications, make a shortcut that uses **Set Focus** (or turns Do Not Disturb on), choose it under **When focus starts**, and choose a matching "off" shortcut under **When focus ends or a break starts**. The Settings footer explains this.

## Preferences

They're stored under `notch.focusTools.*`: `keepAwakeDuringFocus`, `keepAwakeSystemOnly`, `automationsEnabled`, `startShortcut` and `endShortcut`. The `stopwatch` and `automationInFocus` keys hold service state. All of them default to off or empty.

## Tests

`NotchFocusToolsTests.swift` has 27 tests in 4 suites:

- **`NotchStopwatchTests`** use an injected clock with separate wall and monotonic time. They cover:
  - pausing and resuming
  - setting the wall clock back and forward on the same boot
  - a relaunch through JSON with a clock change while closed
  - a restart's fall back to wall time, clamped at zero
  - a monotonic clock that's behind its anchor
  - lap splits, the lap cap and reset
  - double start
  - formatting
- **`NotchKeepAwakeTests`** cover:
  - expiry for duration and until-time sessions
  - range rejection
  - release after expiry
  - automatic mode on and off
  - a manual session's precedence, and the automatic mode taking over when it expires
  - until-time choosing today or tomorrow
- **`NotchFocusAutomationTests`** cover:
  - the baseline
  - a single start and a single end through repeated observations and pause or resume
  - a break after completion not firing again
  - a break straight from focus
  - stopping and starting again
  - a focus that ended while Eave was closed
  - name validation, URL encoding of `&` and `+`, and list parsing
- **`NotchFocusMiniChartTests`** cover:
  - seven bars with weekday labels, today and future days
  - breaks excluded
  - scaling to the peak, the goal or 30 minutes
  - the single read range
  - slider snapping
  - module heights

`./scripts/test.sh` passed 356 tests, and `./scripts/build.sh` built with no warnings. The renders were checked through a temporary gallery edit, which was reverted.

## Manual checks

1. **Keep awake.**
   - Choose **Keep Awake for 15 minutes**. Run `pmset -g assertions` and look for `PreventUserIdleDisplaySleep` named "Keep awake from the Eave notch".
   - The cup appears on the closed tab while no timer runs. **Stop Keeping Awake** clears both.
   - With **Let the display sleep** on, the assertion is `PreventUserIdleSystemSleep`.
   - Quit Eave during a session, and the assertion is gone.
2. **Until a time.** Set a time two minutes ahead. The assertion and the cup disappear at that time, including after sleeping and waking the Mac in between.
3. **Automatic mode.** Turn on **Keep awake during focus sessions**, start focus, pause, resume and stop. The assertion follows running only.
4. **Shortcuts.**
   - Make "Focus On" and "Focus Off" shortcuts with **Set Focus**, enter them, and run a short focus.
   - Check whether the signed, sandboxed build ran them through the command line or through the URL. The Settings status says "Ran" for the command line or "Asked Shortcuts to run" for the URL.
   - With the URL, note whether the Shortcuts window comes forward.
   - Check that each shortcut runs once per transition, and that pausing doesn't run either one.
5. **Stopwatch.**
   - Start it and lap a few times. Quit and relaunch: it's still running with the same total and laps.
   - Change the time zone in System Settings: the total doesn't jump.
   - Its closed-tab digits tick each second and stop when you pause.
6. **Slider and keyboard.** Tab to the slider and use the arrow keys (5-minute steps). Then check the slider, the chips and the stopwatch buttons with VoiceOver.
7. **Accessibility settings.** Check Increase Contrast (the bar contrast) and Reduce Motion (no header color animation).

## Not done

- **A right-click menu on the closed tab.** `NotchCompactTab.swift` belongs to another stream. The module's right-click menu and its cup menu cover this.
- **Recording keep-awake and shortcut runs in ADR 0017.** That file is the coordinator's. Neither needs an entitlement: IOKit power assertions are public, `Process` runs a system binary inside the sandbox, and the URL scheme is Shortcuts' documented one.
