# Notch file shelf (2.6 · Notch Platform)

The Shelf module holds copies of whatever is dropped on the notch, so they can be dragged into another app later. It follows ADR 0017. It needs no new permission or entitlement: there's no Downloads access and no bookmarks entitlement, because the shelf only ever holds its own copies.

## Files

| File | What it holds |
| --- | --- |
| `EaveDomain/ShelfIndex.swift` | Pure rules: `ShelfEntry`, `ShelfIndex` (decode, migration, reconcile), `ShelfRetention`, `ShelfCleanup`, `ShelfLimit`, `ShelfNaming` |
| `EavePlatform/ShelfFiles.swift` | The shelf folder: prepare, index load and save, copy in with progress, unique-name adoption, removal |
| `EavePlatform/ShelfConversions.swift` | ImageIO conversion, PDFKit PDF, NSFileCoordinator ZIP, Vision background removal |
| `Eave/ShelfStore.swift` | The `@MainActor` store (`controller.shelf`), thumbnails, drag-out, Quick Look and share bridges, `ShelfActivityProvider`, preferences and `NotchShelfSettings` |
| `Eave/NotchShelfModule.swift` | The module view |

## Storage

- Everything lives in `Application Support/Eave/Shelf/` inside the app container. The folder is excluded from backups (`isExcludedFromBackup`, which covers its contents).
  - `Items/` holds the copies, one per entry, with unique names.
  - `Index.json` holds order (most recent first), pins, added dates, sizes and a drag-out time.
  - `Work/` stages copies and conversions, so a half-written file never shows up in `Items/`. It's cleared each time the shelf opens.
- A dropped file or folder is copied with `FileManager.copyItem`, which clones on APFS, then moved into `Items/`. A move that hits an existing name retries with the next free name, so simultaneous drops never overwrite each other.
- Names collide case-insensitively, like APFS: "Report.pdf", then "Report 2.pdf" and "Report 3.pdf". Dropping "Report 2.pdf" again continues the count. Slashes, colons and leading dots are replaced, and names stay within 255 bytes with the extension kept.
- Text becomes a `.txt` file named after its first line, up to 40 characters. A URL (or text that is only an http(s) address) becomes a `.webloc` named after its title or host. An image without a file, for example one dragged from a browser, is saved from its file representation.
- Items above 4 GB are refused with a message that names the item and its size. Sizes are measured off the main actor, and folder measurement stops once past the limit. Copies of 64 MB or more show a progress bar, sampled from the destination twice a second while the copy runs.
- On start the index is matched to the folder. Entries whose file is gone are dropped. Files the index doesn't know about, for example after a crash between copy and save, are adopted. A damaged index loads as empty, and the files are adopted again. The pre-release bare-array format migrates. Missing fields take defaults.
- Saves run off the main actor, one after another.

## Using items

- **Selection.** Click selects, Command-click toggles and Shift-click extends. Left and Right move the selection, and Shift extends it. Command-A selects all. Delete removes, Return opens and Command-C copies. Clicking empty space clears the selection.
- **Drag out.** Dragging a tile starts an AppKit `NSDraggingSession` whose items are file `NSURL`s. Finder, browsers and Canvas upload fields get real file URLs. Dragging a selected tile drags the whole selection as a pile. The source allows only `.copy`, so Finder never moves a file out of the shelf folder.
  - The brief asked for `NSItemProvider`, but `NSItemProvider` isn't an `NSPasteboardWriting` on macOS and SwiftUI's `onDrag` carries only one provider. An `NSURL` writer puts the same public file URL on the pasteboard, works for several items at once, and reports when the drag ends.
  - **Remove items after dragging them out** (off by default) hides an unpinned item once another app accepts it. Its file stays for one hour (`ShelfCleanup.dragOutGrace`), because a browser upload field reads the file when the form is submitted, not when it's dropped. Dropping a tile back on the shelf is refused and doesn't count.
- **Pin.** Pinned items show a pin badge and are exempt from cleanup.
- **Cleanup.** Retention is 1 day, 3 days (default), 1 week or Never (`notch.shelf.retention`). Cleanup runs in `notchDidStart`, then after a one-day sleep with an hour's tolerance, never in a loop. It also runs when retention changes, and once when a dragged-out file's hour is up. `notchDidStop` cancels both sleeps.
- **Quick Look.** Space, a double-click, the eye button or the context menu opens `QLPreviewPanel` for the selection (or the first item). Opening it pins the shelf, so the panel stays while the preview shows. An empty anchor view behind the module takes first responder and accepts preview-panel control, then gives first responder back when the preview closes. Because the notch panel can't become main, a fallback feeds the panel directly if it didn't find the anchor. A single click selects rather than opening Quick Look, because click also drives multi-select and drag.
- **Thumbnails.** `QLThumbnailGenerator` makes them, only for tiles the lazy strip has created. They're cached in memory (120 entries) and dropped when an item is removed. The file-type icon shows until a thumbnail is ready.
- **Reveal, Copy, Share, AirDrop.** Reveal uses `activateFileViewerSelecting`. Copy writes file URLs, and a single text item or link also carries its text or address. Share shows `NSSharingServicePicker` under the toolbar button. AirDrop calls `NSSharingService(named: .sendViaAirDrop)` directly. The toolbar acts on the selection, or on every item when nothing is selected.
- **Add Files…** opens an `NSOpenPanel`, covered by the existing user-selected read-only entitlement.

## Actions

All run in detached tasks and show in the header with a Cancel button. Each writes into `Work/` and moves its result onto the shelf.

- **Convert to JPEG or PNG** with ImageIO (`CGImageDestinationAddImageFromSource`), which keeps orientation and metadata and covers HEIC to JPEG. Transparent areas become white in a JPEG. Images already in the target format are skipped.
- **Make PDF / Combine into PDF** with PDFKit, one page per image at the image's size, in shelf order.
- **Compress** with `NSFileCoordinator` `.forUploading` on a folder, which needs no `Process`. A single folder zips as itself. Anything else is first cloned into a folder named after the archive.
- **Remove Background** with Vision `VNGenerateForegroundInstanceMaskRequest` on the upright image, saved as "<name> cutout.png". An image with no subject gives a message.
- Conversions check for cancellation between steps. A large file copy can't be stopped midway, because `FileManager.copyItem` has no cancellation, but Cancel discards its result.

## Closed tab and settings

- `ShelfActivityProvider` (`eave.shelf`) shows a tray badge and the item count. It's ambient and 72 points wide, opens Shelf, and is registered in `NotchActivityRegistry.swift`. It ships on by default and is controlled by **Show item count on the closed tab** (`notch.shelf.showActivity`).
- Settings → Notch → Shelf has the retention picker, both toggles, a note about copies and backups, **Show Shelf Folder** and **Remove Unpinned Items**.

## Accessibility

- Each tile is one VoiceOver button, for example "Report.pdf, file, pinned", with selected state. Its actions rotor has every context-menu action.
- Errors and confirmations are announced. The header reads the item and selection counts.
- Under Increase Contrast, selected tiles get a border, the empty drop zone's dashed border is stronger and the drop highlight is thicker. Motion uses `JMotion.standard` and is off under Reduce Motion or with **Animate changes** off. The module uses solid fills, not materials.

## Skipped: shake to summon a floating tray

A global `.leftMouseDragged` monitor doesn't need Accessibility (only key events do). Even so, I left this out. It would be a second always-on global drag monitor while the notch is enabled, next to the shell stream's drag-enter detection. It would also need a new floating panel outside the shell's two panels. A better route is for the shell's monitor to report a shake gesture later, with the tray as an unpinned Shelf.

## Tests

`Tests/EavePhaseZeroTests/NotchShelfTests.swift` has 23 tests in 5 suites:

- **NotchShelfIndexTests:** round trip, bare-array migration with missing fields, damaged index, reconcile, and on-disk persistence with backup exclusion.
- **NotchShelfRetentionTests:** the 3-day default, every period's boundary, pinned exemption and the drag-out grace, all with a fixed `now`.
- **NotchShelfNamingTests:** collisions, sanitizing, text and link names, the webloc plist, and copies that avoid existing names.
- **NotchShelfLimitTests:** the 4 GB boundary and message, and folder sizes.
- **NotchShelfConversionTests:** PNG to JPEG and back, HEIC to JPEG when the encoder exists, a non-image refused, a two-page PDF, a multi-item ZIP and a single-folder ZIP checked by magic bytes and entry names, and cancellation. All use synthetic images in a temporary folder.

## Manual checks

1. Drag a Finder file, a folder, a Safari image, a Safari link and some selected text onto the open Shelf. Each appears with a thumbnail or icon.
2. Drag a file larger than 64 MB from an external disk and watch the progress bar. Try a file over 4 GB and read the refusal.
3. Drag one item, then a multi-selection, to Finder, to a browser upload field (a Canvas assignment) and to Mail. Finder should copy, not move.
4. Turn on **Remove items after dragging them out**, drag an item to a browser upload field, then submit the form within the hour. The upload should succeed.
5. Select items and press Space. Quick Look should open, and Space or Escape should close it, with the notch staying open. Also try a double-click.
6. Test Share and AirDrop, and check the AirDrop window comes to the front.
7. Convert a HEIC photo to JPEG, combine two images into a PDF, compress a folder and remove a portrait's background. Cancel a long conversion.
8. Pin an item, set retention to 1 day, change the Mac's clock (or wait), and confirm only unpinned items go.
9. Check that the closed tab shows the tray count, and that the setting hides it.
10. With VoiceOver, check the tile labels, the actions rotor and the announcements. Also check Increase Contrast and Reduce Motion.

## For the coordinator

Gallery surfaces worth adding to `RenderGallery.swift`. `ShelfStore.preview(_:selected:)` shows entries without files:

- `notch-shelf-empty`: `controller.shelf.preview([])` with module `.shelf`.
- `notch-shelf`: seven synthetic entries, one pinned and two selected, with module `.shelf`.
- `notch-compact-shelf`: the same entries with module `nil`. In my render beside the deadline signal, the deadline text read "4 d…" at 72 points. That's worth a look from the activities stream.
