# Notch clipboard history and quick notes

The clipboard and notes stream of 2.6 · Notch Platform. Status: implemented and unit-tested. The manual checks below are outstanding. See [ADR 0018](../adr/0018-clipboard-history.md) for the privacy rules and [ADR 0017](../adr/0017-notch-platform.md) for the notch contracts.

## What shipped

- **Clipboard history, off by default.** `ClipboardHistory` (`Sources/Eave/ClipboardHistory.swift`) polls `NSPasteboard.general.changeCount` every 1 s with 0.5 s tolerance. It polls only while history is on and the notch is enabled, and only between `notchDidStart()` and `notchDidStop()`. It reads content only when `accessBehavior` is `.alwaysAllow`. Under `.default`, `.ask` or `.alwaysDeny` capture pauses and the module and Settings explain how to allow Eave in **Paste from Other Apps**. They open that pane directly (`Privacy_Pasteboard`, verified in the system's privacy extension). Under `.default` they also offer one **Ask macOS** read, so macOS lists Eave there. That read is offered once per launch.
- **What is never stored.** The concealed, transient and auto-generated markers, built-in password managers, an editable exclusion list (type a bundle ID or **Choose App…**) and Eave's own writes. Every rule runs before content is read. The rules are in `ClipboardExclusion` (`Sources/EaveDomain/ClipboardRules.swift`).
- **Items.** Text, links, email addresses and hex colors (detected from text, with a swatch), colors from color wells, images and file references. Images are stored as a PNG downscaled to 1,600 px plus a 160 px thumbnail, and files by name and path only. Copying the same thing again moves the item to the top.
- **Search** covers text, colors, file names and paths, and text in images. Vision `VNRecognizeTextRequest` runs off the main actor, one image at a time, once per image.
- **Actions.** Click, Return or Space copies an item back and shows "Copied — press ⌘V". VoiceOver announces it too. The row menu and context menu offer Open Link, New Email, Copy as Plain Text, Copy Hex Value, Copy Path, Show in Finder, Copy Text from Image, Add as Google Task, Pin and Delete. The options menu offers Clear History, the activity toggle and turning history off.
- **Keyboard.** ↑ and ↓ move the selection, Return or Space copies, ⌘F focuses search and ↓ from search returns to the list.
- **"Copied" activity.** `ClipboardActivityProvider` (ambient, 112 pt, opens Clipboard) shows for 2 s after each capture. It's off by default under **Show "Copied" in the closed notch** and registered in `NotchActivityRegistry.swift`.
- **Retention.** 200 items and 7 days by default, adjustable in Settings. Pinned items are always kept. History is stored in `Application Support/Eave/Clipboard`, a folder with 0700 permissions that's excluded from backups. Nothing is logged, and errors show only as a generic message.
- **Quick notes.** `NotchNotes` (`Sources/Eave/NotchNotesModule.swift`) shows a list and an editor. Pinned notes come first, then the newest. Pin, Delete, Copy and Send to Google Tasks are in the note's menu, and ⌘N starts a note. Notes autosave 0.5 s after the last edit to `Application Support/Eave/Notes/notes.json`, which is backed up. They also save at once when the notch stops. Blank notes aren't saved.
- **Google Tasks.** `NotchTaskHandoff` reuses the Tasks module's capture path, `GoogleWrites.enqueue` on enabled, editable task lists, with no due date. It shows one button when there's one list and a menu when there are several. The first line becomes the title and the full text the notes.
- **Settings → Notch → Clipboard and Notes.** Turning history on shows an alert explaining what is stored before capture starts. The section also shows the paused state, the limits, the activity toggle, exclusions, the item count and Clear History.
- **Storage.** `LocalJSONFile` and `ClipboardImageFiles` (`Sources/EavePersistence/NotchLocalFiles.swift`) write atomically. Each save carries a generation number, so an older save never overwrites a newer one.

## Skipped, and why

- **One-click paste into the other app.** Posting ⌘V needs Accessibility permission, which isn't approved. Eave copies the item and asks you to press ⌘V.
- **Returning keyboard focus after editing a note.** The note editor makes the panel key only while editing, through `controller.focusInput()`. Shell code can't hand key status back to the previous app without the expanded panel, which is private to `Notch.swift`. The shell stream needs to add a helper, `NotchController.releaseInput()`. It would restore `becomesKeyOnlyIfNeeded = true` and give up key status without closing the panel, for example by ordering the expanded panel out and straight back in with `orderFrontRegardless()` while suppressing the occlusion-close path. Until then, focus returns when the notch collapses. **Done** (⌘Return) ends editing and saves.
- **Moving an item to the top when copied back.** Rows would jump during keyboard navigation, so they stay in place.

## Tests

`Tests/EavePhaseZeroTests/NotchClipboardTests.swift` has 38 tests in 5 suites (77 cases with arguments):

- **`ClipboardExclusionTests`**: each marker, password manager IDs (case-insensitive, whole components only), the person's list, self-writes by change count, the writing flag and the source marker, an empty pasteboard and list normalization.
- **`ClipboardDetectorTests`**: links, including bare `www.`, and non-links (`javascript:`, `file:`, embedded links). Also emails, including `mailto:`, and malformed addresses, plus `#RRGGBB` and `#RGB` colors, their components and non-colors.
- **`ClipboardHistoryListTests`**: deduplicating consecutive identical copies, moving a repeat to the top while keeping its pin, age and item-limit pruning with pinned items kept, search across text, colors, files and recognized text, one-time recognition, pinned-first order and summaries.
- **`NotchLocalFileTests`**: history and notes round trips, backup exclusion and 0700 permissions, generation ordering, and image file removal including orphans.
- **`QuickNoteTests`**: ordering, blank reuse and removal, title and body splitting, the length cap and the file round trip.

The full suite passes (367 tests in 32 suites). `./scripts/build.sh` builds with no warnings on Swift 6.4. The signed Release build wasn't run.

## Render gallery surfaces for the coordinator

These were added temporarily, checked and reverted. Each uses `notchSurface(_:model:module:)` with a hook that runs on the preview controller before content renders. `showPreview` marks the service as a preview, so it never reads or writes files.

- `notch-clipboard`: `controller.clipboard.showPreview([...])` with a text, a link, a pinned `#3A7BD5`, an email, an image (`recognizedText: "Problem set 3"`, fingerprint `"image:x"`) and a file.
- `notch-clipboard-paused`: one text item with `status: .needsAccess(.default)`.
- `notch-clipboard-off`: `showPreview([], status: .off)`, the introduction.
- `notch-notes`: `controller.notes.showPreview([...])` with three synthetic notes, one pinned.

## Manual checks

1. **Off by default.** After installing, open Settings → Notch → Modules and show Clipboard. The module should say history is off and explain what is stored. Nothing should be captured.
2. **Turning it on.** Click **Turn On Clipboard History**. Expect the paused banner (Eave isn't allowed yet). Click **Ask macOS** once. macOS should show one paste alert and no more after it. Then click **Open Settings**. Paste from Other Apps should open with Eave listed. Set it to Allow, and quit and reopen Eave if copies still aren't captured.
3. **No repeated prompts.** With Eave set to Ask or Deny, copy in several apps. There should be no alerts, and the banner should stay.
4. **Capture.** With Allow set, copy text, a link, an email address, `#FF8000`, a screenshot (⌃⇧⌘4) and a file in Finder. Each should appear once. Copy the same text twice: one item. Search for a word that appears only inside the screenshot.
5. **Exclusions.** Copy a password from Passwords or 1Password: nothing appears. Add an app under **Choose App…**, then copy from it: nothing appears.
6. **Copy back.** Click an item. "Copied — press ⌘V" should appear, and ⌘V in another app should paste it. The copy back shouldn't create a new item.
7. **Keyboard.** Pin the module open, then use ↑ and ↓, Return and ⌘F. Check Space too.
8. **Actions.** Try Open Link, New Email (Mail opens a draft), Copy as Plain Text, Copy Text from Image and Add as Google Task on a test list. Then try Pin, Delete and Clear History.
9. **"Copied" activity.** Turn on **Show "Copied" in the closed notch**, copy something with the notch closed and no timer running. "Copied" should show for about 2 s.
10. **Notes.** Create notes, quit and reopen Eave, and check they're still there in order. Try Pin, Delete, Copy and Send to Google Tasks. While typing, keys should go to the note. After **Done** or collapsing the notch, they should go back to the previous app.
11. **VoiceOver** reads rows as kind, time and summary, and the Pin and Delete actions work. The copy announcement is spoken. Check Increase Contrast borders on the selected row and swatch.
12. **Idle energy.** In Activity Monitor, compare Eave's wakeups and energy with clipboard history on and off.

## Risks

- The source app is the frontmost app when the change is seen, up to about 1.5 s after the copy, unless the copying app sets `org.nspasteboard.source`. A copy made just before switching apps can be attributed to the next app. Password managers set the concealed marker, which doesn't depend on this.
- Whether reading `types` alerts under `.ask` isn't documented. Eave reads types only under `.alwaysAllow`, so it doesn't matter here.
- Text that apps don't mark as concealed can still be sensitive. The off switch, short retention and Clear History are the mitigations.
- Turning history off keeps saved items until they expire or are cleared, as the ADR records.
