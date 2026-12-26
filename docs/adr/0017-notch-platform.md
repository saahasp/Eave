# 0017 · Notch platform

Accepted December 23, 2026, for Eave 2.6 · Notch Platform. Builds on [0001](0001-top-of-screen-timer-readout.md) for the timer readout, [0003](0003-horizontal-notch-panel.md) and [0005](0005-daily-focus-and-sizing.md) for panel geometry and sizing, and [0004](0004-notch-task-summary-and-capture.md) and [0009](0009-deadline-presentation-and-today-focus.md) for the closed tab's task badge and deadline signal. Superseded in part by [0022](0022-island-notch.md): on a display with a housing, the closed tab beside the housing is now an island centered on it.

## Context

2.6 turns the notch into a platform: a file shelf, clipboard history and notes, system readings, agent activity, weather, focus tools, and live activities from several sources on the closed tab. Eight streams build these in parallel. In 2.5 one 1,100-line `NotchContent.swift` held the closed tab, every module and the settings, and the closed tab chose among hard-coded states. Parallel work there would collide on every change, and the closed tab had no way for new sources to appear.

## Decision

### One file per module, one owner per file

`NotchContent.swift` keeps only the shell: panel chrome, the module bar and module dispatch. The closed tab is `NotchCompactTab.swift`. Each module is a `Notch<Name>Module.swift` view with its own state, so leaving a module resets its editors as before. Services stay separate from views (`NotchMusic.swift` and `NotchCamera.swift`). Every file the streams need exists up front and is in the Xcode project, so no stream edits `project.pbxproj`.

| Stream | Files |
| --- | --- |
| Shell | `Notch.swift`, `NotchContent.swift`, `NotchInteraction.swift`, `NotchSettingsView.swift` |
| Live activities | `NotchActivities.swift` (contract), `NotchActivityProviders.swift`, `NotchSystemActivities.swift`, `NotchCompactTab.swift`, `EaveDomain/NotchActivityLayout.swift` |
| Calendar and weather | `NotchCalendarModule.swift`, `NotchWeather.swift` |
| Focus tools | `NotchFocusModule.swift`, `FocusTools.swift` |
| Shelf | `NotchShelfModule.swift`, `ShelfStore.swift` |
| Clipboard and notes | `NotchClipboardModule.swift`, `ClipboardHistory.swift`, `NotchNotesModule.swift` |
| Media and system | `NotchMusicModule.swift`, `NotchMusic.swift`, `NotchCameraModule.swift`, `NotchCamera.swift`, `NotchSystemModule.swift`, `SystemStats.swift` |
| Agents | `NotchAgentsModule.swift`, `AgentActivity.swift` |
| Shared, one line each | `NotchActivityRegistry.swift` |

`NotchTasksModule.swift` and `NotchCountdownsModule.swift` have no 2.6 stream. Changes to `NotchActivities.swift`, `NotchModule` or `NotchContext` affect every stream and go through the primary agent.

Extension points, so streams stay in their own files:

- **Module layout.** Each module declares `static let <module> = NotchModuleLayout(naturalSize:sizesItself:minimumHeight:showsNowPlaying:)` beside its view. The shell reads it for sizing, the camera's minimum height and whether the Now Playing row shows.
- **Services.** `NotchController` owns one service per stream (`interaction`, `weather`, `focusTools`, `shelf`, `clipboard`, `notes`, `systemStats`, `agents`). Each is created with `init(context: NotchContext)` and conforms to `NotchService` (`attach(to:)`, `notchDidStart()`, `notchDidStop()`). Initializers have no side effects, because gallery renders create a controller that never starts.
- **Preferences.** Each stream has its own small `@Observable` object on `NotchPreferences` (`settings.shelf` and so on) with keys `notch.<stream>.<name>`.
- **Settings.** Settings → Notch renders one section view per stream, each defined in its stream's file with `init(settings:controller:)`: `NotchInteractionSettings` (the existing Interaction toggles), `NotchActivitySettings` (the existing Compact display toggles), `NotchCalendarSettings`, `NotchFocusToolsSettings`, `NotchShelfSettings`, `NotchClipboardSettings` (notes too), `NotchMediaSystemSettings` and `NotchAgentsSettings`. Until filled in, they render nothing.
- **Opening the notch.** `NotchController.show(module:pinned:)` opens a module for code outside the shell and returns false when the notch is off or unplaced, or the module is hidden.
- **Drag enter.** `NotchInteraction.fileDragEntered()` is the documented hook: the shell stream detects file drags near the notch and calls it, and it opens Shelf as an unpinned preview. Detection isn't built yet.

### Modules and migration

`NotchModule` gains Shelf (tray), Clipboard, Notes, System and Agents, each a "Coming soon" placeholder until its stream builds it. `NotchModuleCatalog.arrange` in `EaveDomain` reconciles `notch.order`, `notch.hidden` and a new `notch.knownModules`:

- A module not yet known joins the end of the order. It starts hidden unless it is visible by default. Only Shelf is.
- This applies to new and existing installs alike. An install without `notch.knownModules` is treated as already knowing the six 2.5 modules, whether or not it ever saved an order.
- Once a module is known, its visibility is the person's choice and is never reset. Unknown or duplicate saved names are dropped.

When many modules are visible, the module strip's buttons narrow from 38 to 24 points instead of overflowing. They keep their 38-point width whenever it fits.

### Live activities

`NotchActivity` is a `Sendable` value with an `id`, a `source` (the provider ID), a `priority`, a `width` class, leading and trailing compact content, a floating-tab `detail`, a style, an accessibility label, optional progress, the `NotchModule` a click opens, an `updated` date and an optional `expires`. Content is a symbol, a small badge symbol, text, a `CGImage`, an app icon, or `.live`, a documented `AnyView` builder for ticking values such as timer digits. A `@MainActor` `NotchActivityProvider` has a stable `providerID` and computes `activities` from observable state. `NotchActivityCenter` (`@Observable`, `@MainActor`) merges registered providers. Each stream registers its provider with one line in `registerNotchActivityProviders`.

Priority rules, in `NotchActivityLayout` (pure and tested):

- Expired activities are dropped. The rest order by priority (`critical`, then `live`, then `ambient`), then by most recent `updated`, then by ID.
- The closed tab shows, in order: the completion cue, critical and live activities, the opt-in calendar preview, ambient activities, and the task badge. Ambient activities never share the tab with critical or live ones.
- At most two activities show, side by side and in proportion to their widths. The second shows only when the combined width fits within the widest tab that still attaches beside the housing (`NotchGeometry.maximumCompactWidth`, the same rule `NotchGeometry` uses to attach) and within 228 points.
- Width classes are the widths already validated beside the housing: 32, 72, 112 and 156 points. One activity sets the tab to its own width. Two set it to their sum. The cue reserves 156 points and the calendar preference reserves 112. On an unnotched display the floating tab is 196 points, or 300 for two.
- Width changes ease over 0.21 s on the display link with the edge at the housing fixed, like module resizes. Under Reduce Motion or with **Animate changes** off they're immediate, and a change of side jumps.
- Clicking an activity opens its module pinned, or closes the panel when that module is already pinned open. With one region the tab is still the "Eave notch" button and the activity is its value. With two regions, each is a button labelled with its own activity.

The built-in `TimerActivityProvider` (`live`, 112 points, opens Focus; `critical`, 156 points, while a completed timer waits) and `DeadlineActivityProvider` (`ambient`, 72 points, opens Tasks) reproduce the 2.5 closed tab and widths exactly, which a test checks across every combination. **Show remaining timer time**, **Show an upcoming Calendar event** and **Show deadlines due within 24 hours** work as before. The display clock still ticks only while the timer digits are actually shown, because the tab reports `showsTimer` and the controller combines it with panel visibility.

### Permissions and services

The maintainer approved clipboard history, the Focus mode indicator and weather, and declined Downloads folder access.

- **Clipboard.** Reading the general pasteboard needs no entitlement. History stays local and in memory or the app container, never in logs. macOS may show its own paste-access alert when Eave reads another app's content. The stream verifies and documents this.
- **Focus mode.** `NSFocusStatusUsageDescription` is in Info.plist. The Focus Status capability (`com.apple.developer.focus-status`) failed provisioning on this signing team: "Entitlement com.apple.developer.focus-status not found and could not be included in profile". The entitlement is not included, so `INFocusStatusCenter` is unavailable. The indicator must use a public signal that needs no capability, or stay unavailable, and must never read private Do Not Disturb stores.
- **Weather.** `com.apple.security.personal-information.location` is in both entitlement files. Info.plist has `NSLocationUsageDescription` and `NSLocationWhenInUseUsageDescription`: "Eave uses your approximate location to show the weather beside today's schedule." Location is When In Use, requested only from an explicit action, and reduced to approximate coordinates before it leaves the Mac. Forecasts come from the free Open-Meteo service: no key or account, no cost, over the existing `network.client` entitlement. Only the coarse coordinates are sent.
- **Shelf.** There's no Downloads access. Shelf holds only what the person drags or picks. Keeping files across launches needs security-scoped bookmarks and an entitlement such as `com.apple.security.files.bookmarks.app-scope`, which must be recorded here before it's added.
- Restricted `com.apple.developer.*` entitlements go only in `EaveDevelopment.entitlements`, because an ad-hoc build can't launch with them. `config/Eave.entitlements` gets only sandbox entitlements.

### `eave://`, a display-only activity API

Info.plist registers the `eave` URL scheme. The app delegate passes each `eave` URL to `AgentActivity.handle(_:)`, which the agents stream implements so local tools can report agent runs for display. Any app or web page can open these URLs, so the route is display-only:

- It never runs commands, opens files or URLs, writes provider data, or changes settings.
- Every field is untrusted: lengths and counts are capped, and unknown keys are ignored.
- Activities it creates expire, and contents are never logged.

Anything with side effects needs its own decision.

### Contract additions made while integrating the streams

The streams needed a few things the first contract lacked. They're part of the platform now:

- `NotchActivity.actions`: inline controls (Pause, +5 min, Stop, Join, Dismiss) that show while the pointer rests on an activity and are offered to VoiceOver as actions. While they show, the closed tab reports `holdsHover` and the shell treats the pointer as near rather than on the tab, so the hover dwell doesn't open the panel over them. A click still opens the activity's module.
- `NotchActivity.compactTrailing`: a shorter trailing form, such as a bare count, used when two activities share the tab.
- Lifecycle forwarding: the controller calls `notchDidStart()` and `notchDidStop()` on the activity center as well as on each service.
- Keyboard: opening or pinning the panel by hover or click never makes it key, so the active app keeps typing. A text field calls `acquireInput()` when it's about to be used and `releaseInput()` when editing ends. The global shortcut is the exception: it makes the panel key once it's on screen, so Esc, ← → and ⌘1–9 work.
- `NotchPresentation.compactTabVisible`, passed to services in `NotchContext.presentation`. The now-playing read and the compact system stat poll only while it's true; an open Music or System module keeps its own cadence.
- Focus tools hold an `IOPMAssertion` for Keep Awake and run named shortcuts with `/usr/bin/shortcuts` where the sandbox allows it, otherwise through the `shortcuts://` URL.
- The Focus indicator uses a `SetFocusFilterIntent` named Eave, which a Focus turns on, instead of the Focus Status entitlement this team can't get.

## Alternatives considered

- **Leave the files whole and coordinate edits.** Eight streams editing one view file and the project file would conflict constantly.
- **Arbitrary views as activity content.** Flexible, but a provider could rebuild the tab every second or break the housing geometry. Value content plus one documented live escape hatch keeps the tab cheap and predictable.
- **Splitting activities around the housing, one on each side.** That needs a second compact panel and new geometry. Two side by side on one side reuses validated placement.
- **Showing every new module by default.** Five unfinished modules would crowd the strip. Only Shelf, the headline feature, starts visible.
- **A service locator for stream objects.** Typed `let` properties on the controller are explicit and checked by the compiler.

## Consequences

- Existing installs gain a visible Shelf placeholder in the module strip and four hidden modules in Settings → Notch → Modules.
- Clicking the timer or deadline signal opens Focus or Tasks rather than the first module in the strip. Tab width changes now animate.
- Stream services and providers are created in every `NotchController`, including gallery previews, so their initializers must stay free of side effects.
- The calendar preview still sits between live and ambient activities. The calendar or activities stream can move it into a provider later without changing the order.
- Without the Focus Status capability, the Focus indicator is limited to public signals until Eave has a paid developer team.
