# Eave 2.1.1 · Stabilization and focus history foundation

Eave 2.1.1 is a small stabilization release that prepares for 2.2. It does not change provider ownership, OAuth scopes, entitlements, signing, write gates or Apple Reminders.

## Scope

- **Study hours.** **Settings → Focus → Study planning** sets when Today offers study time, in 30-minute steps. The window must be at least an hour long, and 8:00 AM–10:00 PM is the default. Today's open windows, the briefing's "free through" time and the save-time recheck all use it. The setting is an optional snapshot field, so 2.1.0 data decodes unchanged.
- **Focus history.** Schema v3 records each finished focus and break interval locally, in the same transaction as the timer transition that ended it. The store exposes reads by day range and by task for 2.2. **Settings → Focus → Focus history** shows how many intervals are stored and offers **Delete Focus History…** with confirmation. No other history UI is added. See [ADR 0007](adr/0007-focus-history.md).
- **Command bar shortcut.** The shortcut was reviewed, unified logging was added, and a manual checklist is below.
- **Personal Google Tasks.** Approval instructions are below. No personal collection was approved and no personal record was changed.

## Command bar shortcut review

The registration uses `RegisterEventHotKey` with an exclusive flag on the application event target. That target receives the event while another app is frontmost. Opening the panel records the frontmost app (unless it is Eave), activates Eave, and makes the floating panel key on the active Space, including over full-screen apps. Escape or a completed command restores the recorded app. Opening a workspace page or an event link deliberately does not. Losing key status to another app closes the panel without restoring anything. A failed replacement keeps the previous registration. Off unregisters the shortcut.

No definite defect was found in the code, so no behavior changed. Two points carry risk and need the physical check:

- macOS 14 and later use cooperative activation. Whether a Carbon hotkey event lets `NSApp.activate()` take focus from another app can only be confirmed with real key presses.
- macOS assigns **⌃⌥Space** to "Select next source in Input menu" under **Keyboard Shortcuts → Input Sources**. On this Mac both input-source shortcuts are disabled. If they are enabled, the system may consume the key before Eave sees it.

Eave now logs, under the app's bundle identifier as subsystem and category `CommandBar`, when it receives the shortcut, whether the panel became key while Eave was active, whether restoring the previous app succeeded, and the status code of any registration failure. Entries contain no personal data.

### Manual checklist

Quit any Eave that is running, install 2.1.1 and open it. Close the main window. In Terminal, run:

```sh
log stream --level info --predicate 'subsystem == "<bundle identifier>" AND category == "CommandBar"'
```

For each of **Safari**, **Finder** and **a full-screen app** (for example Safari in full screen):

1. Click inside the app so it is frontmost.
2. Press **⌃⌥Space** on the physical keyboard. The panel should appear on the current Space with the search field focused. Type a few letters to confirm the keystrokes reach the panel. The log should show `Shortcut received` and then `Eave active: true; panel key: true`.
3. Press **Escape**. The panel should close and the app from step 1 should become frontmost again, without a Space switch. The log should show `Restored previous app: true`.
4. Reopen the panel, choose a harmless command (for example the agenda preview) and complete it. Focus should return to the same app.

Then, still with the main window closed:

5. Open a second app's window over the panel by clicking it. The panel should close.
6. In **Settings → General → Command bar**, choose **⌃⌥⇧Space**. Confirm the old combination no longer opens the panel and the new one does from Safari. Repeat for **⌃⌥J**.
7. Choose **Off**. Confirm none of the three combinations opens the panel, and that **Workspace → Command Bar** and the menu bar's **More** menu still do.
8. **Registration conflict.** In **System Settings → Keyboard → Keyboard Shortcuts → Input Sources**, enable "Select next source in Input menu" (⌃⌥Space), then choose **⌃⌥Space** in Eave again. Note whether Settings shows "⌃⌥Space is unavailable", whether the panel opens, and what the log shows. Disable the system shortcut again afterwards and restore your preferred Eave shortcut.

**Status: skipped by choice for 2.1.1.** The command bar is rarely used. Physical cross-app activation remains unverified, and the checklist stays available for a later release.

## Personal Google Tasks approval

The approval flow (`GooglePersonalCollectionSettings` and `CollectionApprovalRow`) and the write gates are unchanged from the 2.1.0 build, where the approval prompt was last exercised and dismissed. It worked in the installed 2.1.1 build (see Verification). An older line in [production readiness](production-readiness.md) says Tasks stale-ETag enforcement is unverified. The later live probe recorded in the same document returned HTTP 412 for stale PATCH and DELETE, and personal Tasks writes require a usable ETag.

1. Open **Settings → Collections**. Under Google reads, make sure the lists you want to approve are enabled for reading.
2. Expand **Write access → Manage Google test writes and personal approvals**. If the write connection is signed in, choose **Reload Eligible Collections**. The section lists every Google Tasks list, including your default list, and every calendar you own, except the Eave Test pair. The default list is excluded only from test writes.
3. For each list you choose, check the displayed account and the exact collection ID, click **Approve Writes…**, read the prompt and click **Approve This Collection**. Approve only the lists you intend Eave to edit. Calendars can stay unapproved.
4. **Verify one harmless edit.** In Google Tasks on the web, create a new task in an approved list, titled for example "Eave 2.1.1 check". In Eave, refresh Tasks, open that task, add a short note and save. Open **Settings → Accounts → Sync Activity** to see it dispatch, then confirm the note in Google Tasks. Mark the task complete in Eave and confirm completion in Google. Delete it in Google Tasks when done. Do not edit existing personal tasks for this check.
5. If anything looks wrong, choose **Revoke Approval** for that list. Queued work for that approval stays blocked, even if you approve the list again later.

## Verification

Automated, on this Mac (macOS 27.2.1, Xcode 27.2, Swift 6.4.2):

- `./scripts/test.sh`: **97 tests in 3 suites passed** (82 from 2.1.0 plus 15 new).
  - `StudyHoursTests` (5) covers the default window, a custom window including a midnight end, `now` past the end, rejection of invalid values, and a 2.1.0 snapshot without the field.
  - `FocusHistoryTests` (10) covers:
    - migration from a v2 fixture with byte-identical snapshot and outbox rows
    - fail-closed behavior for a newer schema
    - pause time excluded
    - skipped and interrupted reasons
    - Pomodoro automatic transitions across a reboot-style relaunch
    - one row under repeated recovery, a stale second writer and a replayed entry
    - stale-writer rollback of history
    - linked task metadata and the by-task query
    - the day-range query
    - delete-all
  - The existing future-schema fixture found that the v3 step was not idempotent when a database reported an older version but already contained the table. The v3 step now uses `IF NOT EXISTS`, like v2.
- `./scripts/build-development.sh Release` succeeded. Eave 2.1.1 (4) passed strict signature verification with the expected bundle identifier and team. Its signed entitlements are identical to the installed 2.1.0 copy.

Installation and live checks, on the installed build:

- The installer replaced the installed copy with 2.1.1 (4). The installed executable is identical to the verified Release build and passes strict signature verification.
- **Migration: passed.** The maintainer confirmed that the v2→v3 migration on a real database preserved the timer, countdowns, daily plans, Google connections and Sync Activity. Today showed no storage error.
- **Personal Google Tasks approval: passed.** The maintainer approved chosen personal lists. A throwaway task created round-tripped a note edit and a completion through Google, and was then deleted. No existing personal task was edited.
- **Command bar shortcut: skipped by choice.** Physical cross-app activation remains unverified.
- **Focus history live session: skipped.** No live history row has been confirmed yet. It will be observed during normal use, through the count in **Settings → Focus → Focus history**.
- **Study hours live check: skipped.** It is covered only by `StudyHoursTests`. Today's rendering of a changed window has not been observed live.
- Still open from 2.0 and 2.1: full-screen Spaces, spoken VoiceOver, Reduce Motion, live network interruption and outbox replay, and notification delivery counts.

## Limits

- History covers intervals finished on 2.1.1 or later. A timer that was already running when you upgrade records no start time.
- A paused interval that is never resolved is not recorded.
- Intervals are attributed to the day they ended.
- Breaks carry no task reference.
- Downgrading to 2.1.0 fails closed with a storage error. The supported rollback is to reinstall 2.1.1 or later (see ADR 0007).
