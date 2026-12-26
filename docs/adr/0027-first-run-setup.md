# 0027 · First-run setup: a guided walkthrough bound to the real settings

Accepted December 25, 2026, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md) for the notch's preferences and module catalog, [0018](0018-clipboard-history.md) for the clipboard confirmation, [0021](0021-weather.md) for location, [0024](0024-notch-privacy.md) for privacy and Touch ID, [0025](0025-claude-usage.md) for Claude Code usage and [0026](0026-public-distribution.md) for the public download.

## Context

Since the public DMG ([0026](0026-public-distribution.md)), people install Eave without having read the README. On first launch they see the Today window's "Connect your work" empty state and a menu bar item. The notch, the reason most people download Eave, is off by default (`notch.enabled` is false), and every module added after 2.5 except Shelf starts hidden. The settings that make Eave useful are spread over six Settings tabs and about fifteen sections. Nothing tells a new person where to start, and there was no first-launch flag at all.

## Decision

### A walkthrough window

- A dedicated `Window("Set Up Eave", id: "setup")` scene, 820 × 600 points, not resizable, with a hidden title bar, a material window background, centered, and with state restoration disabled. It appears in the Window menu like any other scene.
- Twelve steps, in order: Welcome, Appearance, the Notch, Modules, Live Activities, Focus, Notifications, Accounts, Music & Weather, Shelf & Clipboard, Privacy & Agents, All Set (`SetupStep` in `EaveDomain/SetupFlow.swift`).
- A step list on the left shows every step with its symbol, a check when completed and "Skipped" when skipped. Any step can be opened from it. A progress bar and "Step N of 12" sit below the list.
- Each step has an animated SwiftUI illustration, a title, a line of copy, and the real controls. The footer has Back, Skip and Continue. Return continues, ⌘[ and ⌘← go back, ⌘] and ⌘→ go forward, and Esc closes the window.
- Steps change with a directional slide, blur and spring (response 0.34, damping 0.9, the notch's feel). Under Reduce Motion they cross-fade and the looping illustrations hold a still frame. Under Increase Contrast cards and the current step get visible borders.
- All Set summarizes what each step turned on, connected or skipped, with a Change link back to the step. **Start Using Eave** closes setup, opens Today and, when the notch is on, opens it to the first module for about 2.4 seconds to show it working. **Open Settings** opens the Settings window.
- It can be reopened from Settings → General → **Run Setup Again…**, the menu bar extra's **Set Up Eave…** row, the Today empty state's **Run Setup…** button and the Window menu.

### No parallel settings store

Every control binds the same storage as its Settings counterpart: `NotchPreferences` and its stream objects (`notch.*` in `UserDefaults`), `@AppStorage("workspace.appearance")`, `CommandPanelController.setShortcut`, `ProductivityModel.setSetting`, `setStudyHours`, `setSound` and `editNudges` (the SQLite snapshot), and the `GoogleConnections`, `CanvasConnection` and `AppleReminders` objects the app already owns. A choice takes effect as it's made; quitting mid-way keeps everything chosen so far. The walkthrough stores only its own progress.

### Permissions

**No new permissions, entitlements, network destinations or dependencies.** The walkthrough asks for nothing by itself. Each system prompt follows a button the person presses, the app's existing rule:

- Notifications: **Allow Notifications…** calls `NudgeCoordinator.requestAuthorization()`.
- Reminders: **Allow Access…** calls `AppleReminders.requestAccess()`.
- Location for weather: turning weather on calls `NotchWeather.setEnabled(true)`, which asks for When In Use ([0021](0021-weather.md)).
- Automation for music players: **Open Music** opens the Music module, whose own Connect action asks, as before.
- Camera: explained only. macOS asks when the Camera module opens.
- Clipboard history: turning it on shows the existing confirmation with `ClipboardCopy.explanation` and the paste-access text ([0018](0018-clipboard-history.md)). **Ask macOS** and **Open Settings…** appear only while capture needs access.
- Touch ID: turning the lock off goes through `NotchUnlock.setRequired`, which asks first ([0024](0024-notch-privacy.md)).
- Claude Code usage: turning it on opens the folder chooser, as in Settings ([0025](0025-claude-usage.md)).
- Google: the person imports their own Desktop OAuth client JSON and presses Connect, which opens the browser as in Settings. The **Guide** link opens the README's `#set-up-google-tasks-and-calendar` section on GitHub, a destination the app already links to.

### First-launch policy

The state lives in `UserDefaults` under three keys, read and written by `SetupStore`:

- `setup.install`: `fresh` or `existing`, decided once. `Entry` calls `SetupCoordinator.resolveInstall()` before `ProductivityApp.main()`, because `NotchPreferences` saves `notch.knownModules` on every first launch. An install is **existing** when the app's persistent defaults domain already has a Eave key (the prefixes in `SetupLaunchPolicy.priorUsePrefixes`, such as `notch.`, `workspace.`, `command-bar.` and `today.`) or the local store `Application Support/Eave/local.sqlite3` exists. Otherwise it's **fresh**. An unrecorded value reads as existing, so an unknown state never interrupts.
- `setup.progress.v1`: `SetupProgress` as JSON: the current step, visited, completed and skipped steps, how many launches opened setup by themselves, and whether it finished. Unknown step names are dropped on decode.
- `setup.completedVersion`: the app version that finished setup, or chose **Skip Setup**.

`SetupLaunchPolicy.decide` then picks one of three actions:

| State | Launch action |
| --- | --- |
| Completed or skipped (`setup.completedVersion` set, or progress finished) | Nothing |
| Fresh, opened by itself fewer than 3 times | Open the setup window, resuming at the saved step |
| Fresh, closed 3 times without finishing | Offer only |
| Existing install | Offer only |

"Offer" puts a **New** chip on the menu bar extra's **Set Up Eave…** row until the window is opened. It never opens a window or a notification. The window opens from `SetupLaunchLink`, attached to the menu bar extra's label, which exists from launch even when Today stays closed. It isn't opened under `--mark-launch`, so launch measurement keeps its single Today window.

Reopening a finished walkthrough starts again at Welcome, keeping the completed marks.

## Alternatives considered

- **A sheet on the Today window.** Today may stay closed at launch, a sheet blocks the dashboard, and it can't be reached from the menu bar alone.
- **Embedding the Settings forms.** The real sections would bring every advanced option into a first-run flow and look like Settings. The walkthrough uses its own compact rows for the essentials, bound to the same storage, and leaves the rest to Settings.
- **A copy of the settings applied at the end.** It would drift from Settings and lose choices on quit. Binding the real storage avoids both.
- **Asking for permissions up front.** It goes against the app's rule of asking only when a feature is used, and people grant more when they understand why.
- **Showing setup to existing installs once.** It would interrupt people who already set Eave up. They get the menu bar offer instead.

## Consequences

- New installs land in a guided walkthrough instead of an empty dashboard, and turn the notch on with one switch.
- A new setting that matters on day one needs a row in a setup step as well as in Settings. Both bind the same property, so there's one source of truth.
- `setup.*` keys are new `UserDefaults` keys. They hold no account data.
- The logic is pure and covered by `SetupFlowTests` with throwaway defaults suites. The window's steps are covered by the render gallery (`setup-*` surfaces) in light and dark.
- Keyboard use, VoiceOver speech and the real permission prompts need manual checks.
