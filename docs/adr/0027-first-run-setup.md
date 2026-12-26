# 0027 · First-run setup: a quick start bound to the real settings

Accepted December 25, 2026, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md) for the notch's preferences and module catalog, [0018](0018-clipboard-history.md) for the clipboard confirmation, [0021](0021-weather.md) for location, [0024](0024-notch-privacy.md) for privacy and Touch ID, [0025](0025-claude-usage.md) for Claude Code usage and [0026](0026-public-distribution.md) for the public download.

Revised December 26, 2026: the 12-step walkthrough became a five-screen quick start, with the detailed steps kept as an optional Customize More path. See [Quick start](#quick-start).

## Context

Since the public DMG ([0026](0026-public-distribution.md)), people install Eave without having read the README. On first launch they see the Today window's "Connect your work" empty state and a menu bar item. The notch, the reason most people download Eave, is off by default (`notch.enabled` is false), and every module added after 2.5 except Shelf starts hidden. The settings that make Eave useful are spread over six Settings tabs and about fifteen sections. Nothing tells a new person where to start, and there was no first-launch flag at all.

## Decision

### Quick start

The first walkthrough had twelve steps through every setting. For someone who just installed Eave that was too long: the goal is to open the app, turn on the notch, connect Google, optionally add a few extras, see what to try, and be done in under a minute.

- **Screens** (`SetupStep.quickStart`): Welcome, Your Notch, Connect Google, Add More, Quick Tour and All Set.
  - **Welcome**: the notch blooms into the island once and holds it open; **Get Started** and a quiet **Skip**. A finished or partly done setup shows **Customize More…** here too, so Run Setup Again reaches it.
  - **Your Notch**: one switch for `notch.enabled` and a live mini island that opens on hover and pins on click. The rest stays at its defaults (opens on hover, shows live updates, hides while sharing), shown as chips. On a Mac with no camera housing (`SetupServices.hasNotchedDisplay`) the copy says the notch floats at the top of the screen, and turning it on also sets `notch.external`, or nothing would appear. Continue is the only way on; there's no separate skip.
  - **Connect Google**: one **Continue with Google** button that connects Tasks and Calendar with one approval ([0028](0028-one-click-google-sign-in.md)), with live status on the island (the card speaks it to VoiceOver): waiting for the browser (with Cancel), finishing, connected with a check for each, which one is missing after a partial grant, or the failure's message with **Try Again**. When the build has no bundled client and none was imported, it explains, in plain words, that Eave uses the person's own free Google key, offers **Open the Guide** (the README guide, first and prominent) and then **Choose Key File…**. Until something is connected, Continue with Google takes Return and the footer offers only a plain **Not Now**, which skips; once connected the footer shows the prominent **Continue**.
  - **Add More**: optional cards for Canvas (an animated how-to for Canvas → Calendar → Calendar Feed, then the link with live validation by `CanvasFeedURL` and `CanvasConnection.connect`), Apple Reminders, Notifications, Weather and Music (the preferred player). Each opens in place and shows a check once it's on (`SetupExtra`).
  - **Quick Tour**: five things to try (`SetupTourStop`): hover the notch, click to pin, swipe to change track, the command bar shortcut and the menu bar item. With a guided on-screen tour available, **Show Me Around** starts it and takes Return, and the footer's Continue is the quieter choice; otherwise the stage plays the stops in turn.
  - **All Set**: what the quick start turned on (`SetupSummary`), each with a Change link. **Start Using Eave** closes setup, opens Today and briefly opens the notch when it's on; **Customize More…** opens the detailed steps.
- **Customize More** (`SetupStep.customize`): the earlier walkthrough's steps, unchanged in what they bind: Appearance, Notch Behavior, Modules, Live Activities, Focus, Notifications, Accounts, Music & Weather, Shelf & Clipboard, and Privacy & Agents. It starts and ends at All Set, and **Back to Summary** returns there at any time.
- **Seams.** `SetupServices` takes `googleActions: SetupGoogleActions` (closures for `canConnectWithOneClick`, `canStart`, `connectAll`, `signIn`, the per-source `state`, `cancel`, `dismissResult`, `needsClientFile`, the client import and a message) and `startTour: (() -> Void)?`. The default, `SetupGoogleActions.live(google:writes:)`, maps `GoogleConnections`' one-click sign-in (`connectAll()`, `signIn`, `isAuthorizing(_:)`). `ProductivityApp` passes `startTour` as `GuidedTourController.start(onFinish:)` ([0030](0030-guided-tour.md)); **Show Me Around** marks setup finished, closes the window, then starts it, and setup doesn't reopen when the tour ends. With `startTour` nil (the render gallery) the stage plays the tour in the window. Both plug in where `ProductivityApp` builds `SetupServices`, and the gallery passes fixed states through the same seam.
- **Layout.** 720 × 600 points, centered. With five screens a step list would only take room from the illustration, so the left rail became a slim progress bar under the title bar ("2 of 5"; "Customize · 4 of 10" on the detailed path). One stage (a small desktop with the island) persists across the quick start; its height and the island's size and content spring between screens instead of being rebuilt.
- **Motion.** Screens slide and fade in the direction of travel (spring, response 0.4, damping 0.88), without blur, which would redraw the page every frame. The island springs with response 0.42 and damping 0.8, the notch's feel. Each screen's content enters in a short stagger; the progress bar's fill springs; the main buttons press in and spring back. The stage advances on one clock that runs only while something moves with it: the welcome bloom (once, then it stops), the Canvas how-to while that card is open, and the tour. It pauses while the window is in the background (`appearsActive`) and resumes where it was. Under Reduce Motion screens cross-fade, content only fades, the welcome island holds open and the tour cross-fades from one stop's result to the next.
- **Keyboard and VoiceOver.** Return presses each screen's main button, Esc closes (progress is saved), ⌘[ and ⌘← go back, ⌘] and ⌘→ forward. The stage is hidden from VoiceOver except on Your Notch, where it's a button that pins the preview; cards read their state ("Allowed", "Not added").

### The window

- A dedicated `Window("Set Up Eave", id: "setup")` scene, 720 × 600 points, not resizable, with a hidden title bar, a material window background, centered, and with state restoration disabled. It appears in the Window menu like any other scene.
- The steps are in `SetupStep` (`EaveDomain/SetupFlow.swift`): the quick start, then Customize More.
- Each Customize More step has an animated SwiftUI illustration, a title, a line of copy, and the real controls. The footer has Back, Skip and Continue. Under Reduce Motion the looping illustrations hold a still frame. Under Increase Contrast cards and buttons get visible borders.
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
- Canvas: nothing is fetched until **Connect**; the link is checked locally as it's typed.
- Google: the person imports their own Desktop OAuth client JSON and presses Continue with Google (or Connect in Customize More), which opens the browser as in Settings. The **Open the Guide** and **Guide** links open the README's `#set-up-google-tasks-and-calendar` section on GitHub, a destination the app already links to.

### First-launch policy

The state lives in `UserDefaults` under three keys, read and written by `SetupStore`:

- `setup.install`: `fresh` or `existing`, decided once. `Entry` calls `SetupCoordinator.resolveInstall()` before `ProductivityApp.main()`, because `NotchPreferences` saves `notch.knownModules` on every first launch. An install is **existing** when the app's persistent defaults domain already has a Eave key (the prefixes in `SetupLaunchPolicy.priorUsePrefixes`, such as `notch.`, `workspace.`, `command-bar.` and `today.`) or the local store `Application Support/Eave/local.sqlite3` exists. Otherwise it's **fresh**. An unrecorded value reads as existing, so an unknown state never interrupts.
- `setup.progress.v2`: `SetupProgress` as JSON: the current step, visited, completed and skipped steps, how many launches opened setup by themselves, and whether it finished. Unknown step names are dropped on decode.
- `setup.progress.v1`: the 12-step walkthrough's progress. When v2 is absent, `SetupStore` migrates it once: launch counts, the offer and whether it finished carry over, step marks keep the names that still exist (v1's `notch` becomes `notchOptions`), and the current step maps to the quick-start screen that covers it. The v1 value is left for older versions.
- `setup.completedVersion`: the app version that finished setup, or chose **Skip Setup**.

`SetupLaunchPolicy.decide` then picks one of three actions:

| State | Launch action |
| --- | --- |
| Completed or skipped (`setup.completedVersion` set, or progress finished) | Nothing |
| Fresh, opened by itself fewer than 3 times | Open the setup window, resuming at the saved step |
| Fresh, closed 3 times without finishing | Offer only |
| Existing install | Offer only |

"Offer" puts a **New** chip on the menu bar extra's **Set Up Eave…** row until the window is opened. It never opens a window or a notification. The window opens from `SetupLaunchLink`, attached to the menu bar extra's label, which exists from launch even when Today stays closed. It isn't opened under `--mark-launch`, so launch measurement keeps its single Today window.

Reopening a finished setup starts again at Welcome, keeping the completed marks. Skip on Welcome marks the quick start's settings screens skipped.

## Alternatives considered

- **A sheet on the Today window.** Today may stay closed at launch, a sheet blocks the dashboard, and it can't be reached from the menu bar alone.
- **Embedding the Settings forms.** The real sections would bring every advanced option into a first-run flow and look like Settings. The walkthrough uses its own compact rows for the essentials, bound to the same storage, and leaves the rest to Settings.
- **A copy of the settings applied at the end.** It would drift from Settings and lose choices on quit. Binding the real storage avoids both.
- **Asking for permissions up front.** It goes against the app's rule of asking only when a feature is used, and people grant more when they understand why.
- **Keeping the 12-step walkthrough as the default.** It covered everything, but most new people need four decisions, not forty. The detailed steps stay one click away.
- **A matched-geometry island per screen.** Matching an island inside each sliding page would slide it with the page. One stage outside the pages keeps the island still while it morphs.
- **Showing setup to existing installs once.** It would interrupt people who already set Eave up. They get the menu bar offer instead.

## Consequences

- New installs land in a quick start instead of an empty dashboard, turn the notch on with one switch and connect Google with one button.
- A new setting that matters on day one needs a row in a setup step (usually a Customize More step) as well as in Settings. Both bind the same property, so there's one source of truth.
- `setup.*` keys are new `UserDefaults` keys. They hold no account data.
- The logic is pure and covered by `SetupFlowTests` with throwaway defaults suites. The window's screens and card states are covered by the render gallery (`setup-*` surfaces, including Google's waiting, connected and client-file states, every Add More card and each tour stop) in light and dark.
- Keyboard use, VoiceOver speech, the real permission prompts, the browser sign-in and the motion itself need manual checks.
