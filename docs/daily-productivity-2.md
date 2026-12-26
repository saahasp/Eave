# Daily Productivity 2.0

## Pomodoro

The running installed copy showed an idle Pomodoro preview of one minute. Focus Settings showed **Default focus = 1 minute** with 5-minute breaks, a 15-minute final break and four rounds. Both start paths read the same persisted duration. The earlier readiness log records an intentional one-minute verification run. The setting explains the observed behavior. The source of the original setting change is inferred from the verification history.

**Settings → Focus → Restore Pomodoro Defaults** sets 25 / 5 / 15 minutes, four rounds and manual phase starts. It preserves ordinary focus length, six quick presets, transition sounds, notification preferences, countdowns and active timers. Legacy preferences continue to supply the Pomodoro length until it is explicitly set or restored. New cycles capture their durations and round limit at start. Reset Interval restores the current interval to its full duration in a paused state. Stop clears the cycle. Skipped focus repeats the same round. Skipped breaks can be followed by the next focus. Relaunch reconciles only the persisted running interval. Automatic starts apply to timely live changes, and do not synthesize unattended rounds.

The single timer model owns commit, expiry, and notification scheduling. The Notification Center request uses the durable interval identifier. Pause, reset and replacement remove obsolete pending requests. Eave plays the selected native sound after a timely completion while active. A background notification, if allowed by macOS and enabled in Eave, uses the system sound when that transition is audible. Previously completed intervals are not sounded on relaunch. Delivery while Eave is closed is owned by macOS.

## Calendar accounts and managed Google Workspace

Additional connections store their own desktop-client configuration and verified Google subject in Keychain, with isolated token refresh, cache, retry policy, and visibility. Reconnect verifies the original subject before persisting a new grant. The original Tasks and Calendar grants, cache paths, and write approvals continue to use their existing storage. Calendar filters and deduplication are display operations. Added read-only sources can never supply a Calendar mutation. Study planning checks the calendars selected for reading across visible accounts. It withholds suggestions if the included coverage is stale, missing or offline.

Google Personal mode allows only the account that created the project to authorize its clients. A client in a Personal-mode project cannot authorize a second account. [Google Auth Platform](https://support.google.com/cloud/answer/15544987)

1. Sign in to Google Cloud with the intended identity. If the organization allows project creation and Personal mode, use a separate project owned by that identity. Otherwise, ask the organization’s Google Workspace administrator about an approved project or an allowlisted OAuth Desktop client. [Google Workspace administrator policy](https://developers.google.com/identity/protocols/oauth2/production-readiness/google-workspace)
2. In the separate project, enable **Google Calendar API**. In **Google Auth Platform → Clients**, create or select a **Desktop app** client and download its JSON. The added connection requests `openid`, `https://www.googleapis.com/auth/userinfo.email`, `https://www.googleapis.com/auth/calendar.calendarlist.readonly`, and `https://www.googleapis.com/auth/calendar.events.readonly`.
3. In Eave, open **Settings → Accounts → Add Google Calendar Account**. Choose the JSON under the new account and use **Connect with Google**. Choose the intended identity in the browser. Review the read-only consent and then choose visible calendars in the account row. Keep the JSON local and outside the repository.
4. If direct authorization is blocked, use Google Calendar's specific-person sharing with the personal Google account at **See all event details**, where organization policy permits external sharing. Accept it in the personal Calendar, then refresh that Eave connection. If the organization permits only free/busy sharing, the application's event reader requires at least reader access, so such a calendar will not supply a complete busy-time feed. [Google Calendar sharing](https://support.google.com/calendar/answer/37082)

## Notch, media and camera

The nonactivating compact AppKit panel fits in a visible auxiliary area directly beside the camera housing. The idle tab shows a small icon and widens for an active timer or the optional calendar readout. The expanded black panel reveals downward from a fixed top edge, centered on the housing. The tab stays in place. Hover uses a 180 ms dwell and a 260 ms exit grace. The panel remains open while the pointer crosses between its two surfaces. Click pins the panel. The animation preference and macOS Reduce Motion can both disable the reveal. A detached panel is available if safe geometry is missing and on unnotched displays when enabled. The expanded view provides quick and custom durations, explicit session replacement, task capture and conditional updates through the existing queue, read-only Reminders, Calendar, countdowns, Music and camera. It runs in the existing process when the main window is closed. It observes screen, Space, session, occlusion and sleep changes. [Apple display geometry](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc?language=_1)

The installed Spotify and Apple Music scripting dictionaries advertise playback access groups. Eave uses their narrowly scoped scripting targets and opts into macOS Automation when the user chooses to connect local players. It sends Apple events to running process IDs, observes launch and termination only while the expanded notch is open, and polls running players according to their playback and existing Automation permission. The compact Now Playing row appears in Focus, Tasks and Calendar only while a player is playing. The explicit Connect action in Music is the only place that can request Automation consent. It extrapolates track progress from a sampled position. Spotify artwork is read only from its HTTPS CDN. Apple Music uses placeholder artwork. [Apple App Sandbox scripting entitlement guidance](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html)

The camera module requests video access on explicit action. It uses an AVFoundation preview layer with only a camera input. There are no recording outputs, retained frames, microphone requests or network capture. Leaving the preview, hiding or collapsing the panel, ending the desktop session, sleeping and quitting stop capture. Reopening the module is required after the lifecycle resets. [Apple camera authorization guidance](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)

## Installation

Build signed EaveDev with the existing Apple Development identity. Quit the daily-use copy before installing to its actual location. For the default location:

```sh
./scripts/build-development.sh Debug
./scripts/install-development.sh --from-built "$PWD/.build/xcode/Build/Products/Debug/Eave.app"
open "$HOME/Applications/Eave.app"
```

The installer checks the bundle identifier, signing identity, team, provisioning profile and signed entitlements before replacing the app. An in-place upgrade accepts only the reviewed camera and player Automation additions. Data remains in the existing container and Keychain. Omitting `--destination` installs under `~/Applications`.

## Verification

| Check | Result |
| --- | --- |
| Automated regression suite | 59 Swift tests passed. Coverage includes cycle restoration and skipped rounds, stale notification identities, six quick presets, scoped Calendar caches, shared Calendar deduplication, notch geometry, media-source selection, and the existing write protections. |
| Build and installation | Apple Development EaveDev built and updated the existing installed bundle. Standalone arm64 Release passed strict signature verification. Spotlight indexed the installed bundle as Eave. Raycast was not checked directly. |
| Live productivity | The installed app launched outside Xcode. Existing Calendar and Tasks both reported sync, and existing items and countdowns were visible. Restore Defaults changed Pomodoro to 25 minutes while ordinary focus remained at one minute. A Pomodoro started and paused from the notch reopened in the main Focus workspace with the same remaining time. The test timer was cleared. |
| MacBook notch | The compact notch remained available with Today closed. The paused digits and phase were fully visible in the panel screenshot. A custom 2:05:00 timer showed all hour, minute and second digits while compact, and was then cleared. WindowServer reported a 196 × 30 point panel with 3 points of clearance below the menu bar and physical safe edge. The built-in display reported a 32-point safe top inset at 2× scale. The final build hid the panel in Eave’s full-screen Space with the setting off and brought it back when returning to the desktop. |
| Optional permissions | The installed Camera module showed its explicit permission action. Music showed its explicit local-player connection action. No camera or Automation consent was granted during verification. |
| External and physical checks | Live managed-account authorization, playback controls with consent, capture and camera indicator shutdown, screen lock, physical sleep, full-screen opt-in, full-screen Spaces owned by other apps, and Notification Center delivery remain unverified. No personal or school provider records were changed. |

### Idle comparison

Both 25-second samples used the same signed installed process before the full-screen adjustment, on battery, with Today closed, no active timer and no open notch modules. Each row is a single sample, so the difference in endpoint footprint is descriptive.

| Notch | CPU, one core | Resident memory | Physical footprint | Package idle wakeups |
| --- | ---: | ---: | ---: | ---: |
| Collapsed | 0.0013% | 149.20 MiB | 112.42 MiB | 6 |
| Disabled | 0.0009% | 164.11 MiB | 103.69 MiB | 4 |

Raw samples are in `.build/daily-notch-on.json` and `.build/daily-notch-off.json`. The installed notch was restored to enabled and left collapsed. The existing standalone notch utility was left in place.

### Remaining product limits

The compact notch prioritizes timer time and can show an upcoming event. While music is playing, the expanded notch can show track details, available artwork and a pause control outside the full Music module. Apple Music currently shows placeholder artwork. Eave has one configurable Pomodoro profile and six editable ordinary timer presets. The direct school connection depends on Google Cloud eligibility and organization policy. A free/busy-only sharing grant needs a separate integration to contribute availability.

### Today and attached notch follow-up

The six-preset segmented control exceeded Today’s Focus column. The picker now uses a menu when the segments do not fit. In the signed EaveDev build, Today showed separate Agenda, Due & Overdue and Focus cards in both Focus and Pomodoro modes. With Today closed, the attached compact view rendered the complete paused `02:04:56` readout. Opening the expanded Focus module preserved the same timer, and the temporary sessions were cleared. The 59-test suite passed, including right and left attachment and detached placement. Xcode built and launched the update, which also launched directly after debugging stopped. The installer was not run against the installed copy in this session.

### Notch polish follow-up

The signed polish build is staged at `.build/notch-polish/Eave.app` and was installed over the daily-use copy with the documented installer. The new build launched directly and retained the existing paused timer. The untouched Today layout showed separate Agenda, Focus and Due & Overdue cards. Closing Today left the attached tab available.

Live MacBook checks verified three repeatable pin and Escape cycles, local Calendar rows grouped by day with timed and all-day entries, and the Due today group with its existing task actions. WindowServer showed the 106 × 32 point tab staying fixed while the 412-point-wide panel grew from its fixed top edge and shrank on close. With Reduce Motion enabled, the panel moved directly between hidden and full size. The original system preference was restored. The 63-test suite passed, including hover decisions, reveal geometry, and the Calendar projection.

Spotify already had Automation access. Paused playback was visible in Music, then playing Spotify appeared in Focus, Tasks and Calendar while the paused `03:36` timer stayed visible. Pressing pause from Calendar hid the row and restored Spotify’s paused state. Apple Music, source quit during playback, physical pointer dwell and travel, the live Overdue group, and an hour-format timer concurrent with playback were not exercised.

### Larger tab targets and compact Music player

The module buttons and collapse control share 44 × 40 point targets. Their sized labels define the hit region, and their hover, pressed, selection and focus decoration leaves the button in control of input. Music uses a larger artwork tile, track and source details, a full-width timeline, and centered transport controls. It uses the current playback state for seek eligibility and falls back to read-only progress if seeking is unavailable. The compact Now Playing row still appears on other eligible modules while music plays. The existing player controller and expanded panel own the same responsibilities, so this layout change does not require a new architecture decision record. [ADR 0001](adr/0001-top-of-screen-timer-readout.md) still governs the timer readout.

The signed installed build was updated through the installer. On the MacBook, the center, padding, and two opposite corners of each module opened it, and the same checks passed for Collapse. Tab moved between buttons with macOS Keyboard Navigation enabled, Space activated the focused module, and Escape dismissed the notch. The original keyboard and notch preferences were restored. The computer-use tool did not reproduce the pointer dwell required to open a hover-only preview.

Live Spotify showed a 4:48 track, accepted a timeline seek, resumed and paused through the new transport, and kept playing when switching from Music to Focus and back. Music showed one full player. Focus showed compact Now Playing while its saved timer stayed paused at `00:36`. Spotify was returned to its prior paused position. A local SwiftUI fixture confirmed the artwork placeholder and two-line treatment for a long title at panel width. Apple Music, native read-only progress, and the permission-required and unavailable player states were not verified live. All 65 Swift tests passed.

### Timer completion cue and horizontal panel

The compact notch acknowledges a live natural completion for four seconds. Automatic Pomodoro advance keeps the new interval digits visible beside the transition label. When the panel is open, the cue appears in its tab strip and leaves the selected module and transport controls available. Reduce Motion uses a static highlight. Sound delivery has one owner per interval through the existing notification path. [ADR 0002](adr/0002-live-timer-completion-delivery.md)

The expanded frame is 472 × 254 points on the MacBook. Focus places the timer beside session controls and presets. Music places artwork beside the player. Tasks and Calendar keep scrolling within the shorter body. The attached tab and reveal stay anchored. [ADR 0003](adr/0003-horizontal-notch-panel.md)

In the signed app, two temporary timers showed **Done** with Today closed, once at zero output and once at 25%. A one-minute Pomodoro showed **Break time** above the new `01:00` readout, then advanced into Focus round two. With the panel pinned, the next **Break time** badge left the new timer and Spotify Now Playing controls visible. The short Focus, Music, Tasks, and Calendar layouts were inspected on the MacBook. The Music layout also fit long metadata in a synthetic render. The original volume, mute, Reduce Motion, Pomodoro settings, and Spotify pause position were restored. The disposable timer was cleared.

The audible playback count, a live completion with Reduce Motion enabled, and hover-only opening were not confirmed. No audio tests were attempted after the user requested silent testing. The 67-test suite passed, including live-only cue eligibility, Pomodoro transition identity, and the horizontal panel geometry.

### App icon, task badge, and dated capture

The signed Xcode and standalone builds package the same `Resources/Eave.icns`. The icon has since been redrawn for the Eave name: a black notch hanging from the top edge of a graphite tile, lit from beneath by a cyan-to-violet glow. `scripts/make-icon.swift` draws it with CoreGraphics on the macOS icon grid, with a simplified variant at 32 pixels and below, and packages it at 16 through 1024 pixels. Finder Get Info displayed the new icon at both sizes in the installed bundle.

With the 472 × 254 point panel closed, the signed notch displayed two open tasks due today. The default Today capture was submitted with Return to the approved Eave Test list. The synced task showed the local Dec 3 due date in Tasks, appeared under Due today, and raised the badge to three. A second capture with No due date synced without a due date and left the count at three. Both test items were completed, and the badge returned to two. A temporary paused timer displayed all four `04:56` digits in place of the badge. The test timer was stopped before completion.

All 68 Swift tests passed, including local midnight rollover, unavailable and known-empty task data, and exclusion of completed, overdue, and undated tasks. Spotlight metadata identified the installed app as Eave. Live visual checks of the zero and unavailable marks and the Dock and Spotlight icons remain open. The task badge and capture decision is recorded in [ADR 0004](adr/0004-notch-task-summary-and-capture.md).

### Compact horizontal notch

The signed installed build measured 472 × 254 points before this pass. The installed update measured 440 × 122 in idle Focus, 440 × 150 with a paused timer, 440 × 111 with one task, and 440 × 170 with capture open over that task. Calendar, Camera, Music, and Countdowns measured 440 × 210. The 38 × 30 point module labels retain full-size hit shapes, selected styling, and keyboard focus styling. The panel remains centered with a fixed top edge, and dense states scroll within their height allowance. [ADR 0003](adr/0003-horizontal-notch-panel.md)

On the MacBook, clicks near the icon padding and corners switched all six modules. The pinned panel stayed open across taller and shorter modules. Calendar showed all-day rows, Countdowns showed its workspace shortcut and deadline rows, Camera reported its active preview and Mirror control, and paused Spotify showed artwork, a seek timeline and transport. Capture displayed the destination and due-date controls with Today selected and returned to the shorter height on cancel. The temporary paused `02:05:00` readout stayed fully visible beside its controls, survived a switch to Tasks and back, and remained on the collapsed notch after Escape. The timer was stopped silently and the task badge returned.

All 69 Swift tests passed. The sizing tests cover dense task lists, capture expansion, playback space, and the fixed upper edge. Many-task scrolling, the compact Now Playing row during active playback, keyboard focus traversal, hover-only pointer travel, and Reduce Motion were not exercised live in this pass. The signed app was installed through the Desktop installer and its packaged icon matched the source.

### Manual notch sizing

Either bottom corner can resize the expanded panel around its fixed top center. Releasing the corner saves one size for all modules. Display geometry clamps the visible frame while leaving the saved preference intact. **Reset to Automatic Size** in Notch settings clears that preference. [ADR 0003](adr/0003-horizontal-notch-panel.md)

In the signed MacBook app, a bottom-right drag resized idle Focus from 440 × 122 to 401 × 108 points. A bottom-left drag brought it to 413 × 115. That size stayed in effect through module changes, Escape and reopen, and a quit and relaunch. At 413 × 115, the paused timer showed all digits, task capture displayed the title, list and both due choices, and Spotify transport was reachable by scrolling. Reset restored 440 × 122 in idle Focus and 440 × 111 in Tasks with one open item. The temporary timer was cleared silently and no tasks were submitted.

The signed update was installed over the daily-use copy. All 71 Swift tests passed, including preference reload, reset, display clamping and restoration of the original dimensions. Hover-only dragging, the cursor shape, and physical display changes were not independently confirmed live.

### Resize grip follow-up

The baseline signed build accepted pinned drags at both corners. A short outward drag changed the width by only half the expected amount in the computer-use check. The updated grips share one native view each for drawing, hit testing and cursor tracking, with a reserved strip below the module controls. The controller tracks screen-space movement and applies each delta to the last clamped size. The grips become interactive when the reveal finishes. The expanded frame keeps its 108-point minimum height in both sizing modes. [ADR 0003](adr/0003-horizontal-notch-panel.md)

**Pinned on the MacBook.** With Today closed, mirrored center drags moved the size from 610 × 220 to 580 × 209 and back. A drag from the edge of the left grip crossed the narrowed panel and released outside it at 390 × 108. A drag from the edge of the right grip restored 610 × 220. A pinned corner also accepted the first drag after bringing Finder forward. Tasks and Escape worked afterward, and the original 610 × 220 preference was restored.

**Hover-only.** The computer-use tool did not reproduce hover opening in either signed build. Hover-only dragging, the native cursor shape, and drag speed and reversal within one physical gesture remain unverified live. The automated suite covers immediate reversal at both limits, mirrored movement, persistence, reset, and display clamping. The signed update was installed in the Desktop app.
