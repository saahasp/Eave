# App Intents notes

The "app-intents" stream. The decision is recorded in [ADR 0013](../adr/0013-app-intents.md).

## What shipped

- `Sources/Eave/EaveIntents.swift` has nine intents, the `EaveShortcuts` App Shortcuts provider and the `IntentContext` main-actor registry.
- `Sources/EaveDomain/IntentSpeech.swift` has the spoken wording, tested in `Tests/EavePhaseZeroTests/IntentSpeechTests.swift`.
- The file is registered in `Eave.xcodeproj` (IDs `A24A11000000000000000001` and `…11`).

| Intent | Mode | What it does |
| --- | --- | --- |
| Start Focus (Minutes optional) | background | `startFocus()` or `startFocus(minutes:)` |
| Start Pomodoro | background | `startPomodoro()` |
| Pause or Resume Focus | background | `pause()` or `resume()` |
| Stop Focus | background | `reset()`, the same as Stop in the menu bar |
| Add 5 Minutes to Focus | background | `ProductivityModel.extendFocus(by:)` |
| Next Deadline | background | the first item from `UpNext.rank` over `OpenWork.entries`, using loaded state only |
| Today's Focus | background | `refreshFocusToday()`, then `focusToday` |
| Open Today / Open Calendar | foreground | the Today window's `openWorkspace` closure |

## Hub edits

`Sources/Eave/ProductivityApp.swift` has two one-line additions:

- `WorkspaceWindowLink.body`, in `onAppear` after `nudges.openWorkspace = open`: `IntentContext.shared?.openWorkspace = open`.
- `ProductivityApp.init`, as the last line: `IntentContext.install(model:google:writes:canvas:)`.

`ProductivityModel.swift` is unchanged. Intents wait on the existing `finishPendingWork()`, which awaits the serialized queue.

## Integration

At integration, Add 5 Minutes was wired directly to `ProductivityModel.extendFocus(by:)`. The intent checks that the session is unchanged and that the remaining time grew.

## Verification

- Verified with `swift-local.sh test --filter IntentSpeechTests`, `test.sh`, `build.sh`, and an unsigned `EaveDev` Debug `xcodebuild`. None produced warnings.
- `Metadata.appintents` is present in `Eave.app/Contents/Resources` with all nine actions and nine auto shortcuts. Timer and answer intents have `supportedModes` 1 (background) and the open intents have 2 (foreground).
- `scripts/build.sh` output has no App Intents metadata, because SwiftPM doesn't run the extractor. Test intents with an Xcode build.

## Manual checks

1. Install a signed build. Check that the Eave actions appear in Shortcuts and in Spotlight, with icons.
2. With Eave running in the background, run each timer action from Shortcuts. Check that no window comes forward and that the menu bar, notch and dashboard update together.
3. Quit Eave, then run Start Focus. Eave should launch and start the timer. A Today window may open, as with any launch.
4. Ask Siri "What's my next deadline in Eave" and "Start focus in Eave", and judge the speech.
5. Run Open Calendar with the Today window closed, then with it open.
6. Run Pause or Resume during a Pomodoro break, and Stop during a paused timer.
