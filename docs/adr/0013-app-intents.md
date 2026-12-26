# 0013 · App Intents for Shortcuts, Spotlight and Siri

Accepted December 18, 2026. Starts the App Intents item of roadmap phase 6. Builds on [0002](0002-live-timer-completion-delivery.md) for the serialized timer path, [0007](0007-focus-history.md) for focus history and [0009](0009-deadline-presentation-and-today-focus.md) for the Up next ranking.

## Context

Eave timer control and deadline answers live in the dashboard, menu bar, notch and command bar. People also want them from Shortcuts, Spotlight and Siri without opening a window. Every surface must stay in sync, so an intent can't keep its own timer or its own copy of state. Intents run inside the app process, and the system may launch Eave to run one, so local state may still be restoring.

## Decision

- **Actions.** `Sources/Eave/EaveIntents.swift` defines nine `AppIntent`s:
  - Start Focus, with an optional Minutes parameter (1 to 180). Without it, it uses the focus length in Settings.
  - Start Pomodoro, Pause or Resume Focus (one toggle), Stop Focus and Add 5 Minutes to Focus.
  - Next Deadline and Today's Focus. These return the answer as a `String` value for Shortcuts and speak it as a dialog.
  - Open Today and Open Calendar.
- **App Shortcuts.** `EaveShortcuts` lists every action with phrases that include the app name, a short title and an SF Symbol. Nine shortcuts is within the system limit of ten.
- **Reaching the model.** `IntentContext` is a `@MainActor` registry. `ProductivityApp.init` installs the one live `ProductivityModel`, `GoogleConnections`, `GoogleWrites` and `CanvasConnection`. The status item and the Today window register the `openWorkspace` closure when they appear, the same closure the notch and nudges use. The status item exists from launch, so Open Today and Open Calendar work even when the Today window was closed at quit. Every `perform()` is `@MainActor`.
  - We didn't use `AppDependencyManager`. It registers one value per type, so it would need four registrations plus a separate path for the window closure. One registry keeps every intent's view of the app in one place.
- **One timer path.** Timer intents call the existing model methods (`startFocus`, `startFocus(minutes:)`, `startPomodoro`, `pause`, `resume` and `reset`). These commit through the model's serialized queue and `applyChange`. Focus history, notifications, the display clock and every surface update exactly as they do for a menu click. An intent then awaits `finishPendingWork()` and checks the saved state before it confirms. Stop matches Stop in the menu bar (`reset`).
- **Readiness.** An intent waits up to 5 s for local state to restore after a cold launch. If storage failed, or state is still restoring, it throws an error with a clear message. If the timer is in the wrong state ("A focus timer is already running", "No focus timer is running"), it answers with a dialog rather than an error, so a shortcut keeps running.
- **Read-only answers.** Next Deadline uses `OpenWork.entries` and `UpNext.rank` with no planned block, the same open-work set as Up next and the nudges. It waits up to 3 s for saved Google and Canvas data to restore. It never refreshes or reaches the network. Today's Focus refreshes the day summary from local history through the model queue. A running focus interval is mentioned but not counted until it ends, matching ADR 0007.
- **Wording.** `IntentSpeech` in `EaveDomain` holds every spoken string and the duration phrasing ("2 hours 15 minutes", "due tomorrow", "overdue by 3 days"), so it's tested without the framework. Date-only Google Tasks deadlines are phrased by civil day and timed Canvas deadlines by duration.
- **Foreground.** Timer and answer intents use `supportedModes = .background` and don't bring a window forward. The open intents use `.foreground`. `openAppWhenRun` is deprecated on macOS 26 in favour of `supportedModes`. A page requested before the Today window has appeared waits in the registry until it does.
- **Add 5 Minutes.** It calls `ProductivityModel.extendFocus(by:)` ([ADR 0012](0012-session-extension.md)) through the same serialized path. When the interval is at the 180-minute limit it answers that the interval can't be extended. Near the limit it reports the minutes actually added.
- **Privacy.** Intents log nothing. Task and assignment titles appear only in the dialog and result value that the user asked for.

## Alternatives considered

- **An App Intents extension.** An extension runs in a separate process and would need its own store access and a cross-process timer handoff. That breaks the single serialized timer path.
- **URL scheme deep links.** These need an Info.plist change, and they can't return values or speak a result.
- **Throwing for every precondition.** A shortcut that pauses an idle timer would then stop with an error. A dialog is enough there.

## Consequences

- No new entitlement, permission, dependency or Info.plist key is needed. Xcode extracts `Metadata.appintents` into `Eave.app/Contents/Resources` at build time.
- `scripts/build.sh` assembles the bundle from SwiftPM output, which doesn't run metadata extraction. Intents are only discoverable in Xcode builds (the signed development build and `EaveDev`).
- Running an intent may launch Eave, which opens the Today window like any launch.
- New spoken strings belong in `IntentSpeech` with tests.
