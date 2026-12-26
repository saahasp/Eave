# Settings, Tasks and Canvas polish (settings-tasks stream)

These are the notes for the lead engineer to fold into `docs/experience.md` and the next milestone note. Ownership, sync semantics, permissions, schema and dependencies are unchanged. Google writes still need per-collection approval, and Canvas stays read-only.

## Settings

- The Settings views now live in `Sources/Eave/SettingsViews.swift`, moved out of `ProductViews.swift` (which now ends at the menu bar view). The file is registered in `Eave.xcodeproj` as `A24F11000000000000000001` (file reference) and `A24F11000000000000000011` (build file).
- Every tab is a grouped `Form`: General (`gearshape`), Focus (`timer`), Notifications (`bell.badge`), Accounts (`person.crop.circle`), Collections (`square.stack`) and Notch (`rectangle.topthird.inset.filled`). Collections stays its own tab so that no setting moves or disappears.
- Each section in the tabs this stream owns has a short footer (`SettingsFooter`, secondary text role). The Notch tab is in `NotchContent.swift`, which another stream owns, so it didn't get footers.
- **Accounts:** each account has one `AccountStatusRow`:
  - the source symbol and color
  - the health in words and a symbol (Connected, Syncing…, Connecting…, Needs reconnecting, Error, Not connected), so color is never the only signal
  - the last sync, updated at most once a minute
  - a detail line for the latest error
  - one primary action (Connect…, Reconnect…, Refresh, Cancel, Grant Access… or Open System Settings…)

  Secondary actions such as Reconnect, Replace Setup and Disconnect are in an "More actions for …" menu. This covers Google Tasks, Google Calendar, each additional Calendar account, Canvas and Apple Reminders. The Google OAuth client import, Advanced setup, Show this account, the per-account calendar toggles and Sync Activity work as before.
- **Reset to defaults:**
  - **Focus → Reset Focus Settings to Defaults…** resets the session lengths, auto-start, presets, sounds and study hours. It keeps the menu bar time (a General setting) and the focus-notification choice. Focus history, timers, countdowns and accounts aren't touched. It's disabled when everything is already at the defaults, and it asks for confirmation.
  - **Notifications → Reset Notification Settings to Defaults…** replaces the old unconfirmed Restore Defaults button. It resets nudge timing, limits, quiet hours and privacy, and ends a pause for today. It asks for confirmation.
  - **Restore Pomodoro Defaults** is unchanged.
- The focus sound Preview buttons are now icon-only, with a help tag and a VoiceOver label. The numeric steppers read their values as minutes.

## Tasks page

- The Tasks page no longer sits in a bordered panel. A sync line shows the last sync or the current problem with Refresh (⌘R, Tasks page only), then Sync Activity, then the list.
- Rows use `jRow`, `JDoneToggle`, `JChip.taskList`, relative due text in the overdue color, a lock symbol for read-only rows and hover `JRowActions`. Every action is also in the context menu and the accessibility actions. Subtasks keep their arrow, completed rows are struck through, and the first line of the notes is shown.
- Pending writes show `PendingWriteLabel`, a symbol plus words: Sync pending, Conflict · see Sync Activity, Needs attention · see Sync Activity or Blocked · see Sync Activity. Rows that need action are tinted orange as well. Today's compact rows use the same label.
- Groups use `JSectionHeader` with counts. The collapsed Completed group uses the same chevron and `JGroupLabel` as `JDisclosure`, and its animation respects Reduce Motion.
- **Search:** ⌘F (the magnifying-glass button) focuses the field. Every whitespace-separated term must match the title, notes or list name, ignoring case and diacritics (`SearchQuery`). Return or ↓ moves to the results. Escape clears the field, then leaves it.
- **Keyboard path:**
  - ↑ and ↓ move a selection (`ListNavigation`), drawn as an accent fill and ring with the VoiceOver selected trait.
  - Return opens the inspector.
  - Space toggles completion only when the existing `canChange` rule allows it (writes approved, not assigned, nothing pending). Otherwise it beeps.
  - Escape clears the selection.
  - Keys are ignored while a text field such as Rename is editing.
  - Rows in the collapsed Completed group are skipped.
- **Empty states:** `ContentUnavailableView` with a recovery action, for loading, not connected (Open Settings), no saved tasks (Refresh), no enabled lists (Open Settings), no search results (Clear Search), an unavailable linked task (Show All in List) and per-scope copy such as "Nothing overdue".
- The inspector uses the title role, the list chip, relative due text and section headers, and explains how to make a read-only list writable.

## Canvas

- The Canvas account row shows the host, its status, the last update and Refresh. Replace Feed Address… and Disconnect… are in the More menu.
- Feed errors show a recovery message (`CanvasFeedClient.Failure.recovery`). Invalid, unreadable or oversized feeds also show a "New Calendar Feed URL" field. Replacing the feed uses the existing `connect` path, which starts a new connection, and the UI says that Done marks reset.
- A **Canvas courses** section lists every course with its color chip, open upcoming and overdue assignment counts, and the next due time (`CanvasPreferences.courseSummaries`, which follows the ADR 0009 baseline, the 48-hour window and Done marks). Each course has an inline display-name field, saved on Return or when focus leaves, with a "Use Course Code" button to clear it.

## Domain and tests

`Sources/EaveDomain/SettingsPresentation.swift` contains `SearchQuery`, `ListNavigation`, `AccountStatus`, `PendingWriteIndicator`, `FocusSettings.resettingFocusPreferences()` and `focusPreferencesAreDefault`, plus `CanvasCourseSummary` and `CanvasPreferences.courseSummaries`. `Tests/EavePhaseZeroTests/SettingsPresentationTests.swift` covers them with 13 tests that use synthetic data only.

## Manual checks outstanding

- VoiceOver: account rows read the name, health, detail and last sync, and the Tasks list announces the selected row and its hint.
- Keyboard:
  - ⌘F focuses search, Return or ↓ enters the list, and ↑/↓/Return/Space/Escape behave as described.
  - Space beeps on read-only rows.
  - Space and arrows type normally in Rename.
  - The selection scrolls into view in long lists (this uses `ScrollViewReader` inside the page's `ScrollView`).
- Reduce Motion: the Completed group and the syncing symbol don't animate.
- Increase Contrast and dark mode: the row selection ring and the account health tints.
- The Reset confirmations, the Canvas feed replacement on an expired feed, and the course-name field saving on focus loss.
