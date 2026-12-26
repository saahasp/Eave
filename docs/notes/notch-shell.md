# Notch interaction shell (2.6, shell stream)

This stream rebuilds how the notch opens, closes and responds to the pointer, trackpad and keyboard, and gathers its settings into one clear page. It changes no provider ownership, sync semantics, schema, dependencies, entitlements or permissions. Global mouse monitors need no permission. Key events are read only from the notch's own panels, never globally.

## What shipped

### The stage machine

`EaveDomain/NotchInteractionMachine.swift` holds the pure state machine: `NotchInteractionState.handle(_:config:)` takes an event and returns effects (`schedule`, `cancelTimer` and `haptic`). `NotchController` feeds it events and applies the stage it settles on.

- **Stages:** `collapsed`, `compact` (the pointer is near and the tab grows), `peek` and `expanded`.
- **Pointer:** `away`, `near(proximity)`, `tab` or `panel`.
- **Timers:** one at a time: `activate` (the hover delay), `expand` (continued hover during a peek), `close` (the closing delay) and `hold` (press and hold).
- **Collapsing:** the machine remembers the stage it's collapsing from, so a pointer that comes back during the collapse animation reopens it, as in 2.5. Explicit closes (a click, Esc, the collapse button, a swipe up, the shortcut) suppress hover until the pointer leaves.

### Motion

- One display-link reveal now springs between any two fractions: 0, a peek's fraction (`NotchPeek.height` = 96 points of the panel: the module strip and the first lines) and 1. Collapsed, peek and expanded morph into each other from wherever the panel is. The surface's layer rounds the visible edge, so a peek keeps its corners.
- `NotchSpring` has Snappy, Smooth and Relaxed presets and a 0.5× to 2× speed. Smooth at 1× is exactly the 2.5 `NotchMotion`, which a test checks. Module resizes and closed-tab width changes use the preset's resize duration.
- **Proximity:** a global plus local `mouseMoved` monitor runs only while the closed tab shows and **Grow the tab as the pointer approaches** is on. Moves far below the notch return before any frame math. Proximity rises in sixths within 90 points of the resting tab.
  - An attached tab grows up to 10 points away from the housing, never past the menu bar room, and 3 points down.
  - A floating tab grows 14 by 4 points from its center.
  - Growth eases on the existing compact display-link driver.

### Hover, click and dismiss

- **Hover:** after the hover delay the notch peeks and plays a trackpad haptic (`NSHapticFeedbackManager`, `.levelChange`). Continued hover expands it fully.
  - A peek shows the module of the top live or critical activity, or else the landing module. It never starts with Camera.
  - A peek always collapses when the pointer leaves. **Collapse hover preview when pointer leaves** still governs an unpinned full panel.
  - With **Peek before expanding** off, the hover delay opens the full panel, as in 2.5.
- **Click:**
  - A click pins the notch open. The module strip has a pin button: a filled accent pin with a tinted, bordered background while pinned, and the VoiceOver value "Pinned" or "Not pinned".
  - A second click, Esc, the collapse button or the pin closes or unpins it.
  - Click outside dismisses an unpinned peek or panel. This uses a global mouse-down monitor plus a local one for Eave's other windows, both installed only while an unpinned panel shows.
  - Press and hold (0.45 s) on the tab expands without pinning, with a haptic. The release click is consumed.
- **Click action:** **Clicking the notch opens** is either "What it's showing" (an activity's module, the peek's module or the landing module) or "The landing module". The second also applies to activity clicks.
- **Right-click** on the tab or the module strip opens quick actions:
  - Pin Open or Unpin
  - Go To a module
  - Notch Settings… (`openSettings`)
  - Hide Notch for 1 Hour. It returns on its own after one one-shot sleep, or from **Show Now** in Settings.

### Gestures and keyboard

- **Two-finger swipes:** down on the tab opens unpinned, with a haptic. Up on the tab or the module strip closes. Sideways on the open panel changes modules. A swipe is recognized once per gesture on its dominant axis, after 26 points, following the natural scrolling setting. Momentum is ignored.
- **Mouse wheel:** a discrete wheel over the module strip changes modules. Scroll events still reach module content.
- **Keys:** while the open panel is key, ← and → (except in a text field) and ⌘1 to ⌘9 change modules. Esc collapses.
- **Global shortcut:** **Toggle notch shortcut** is Off by default, or ⌃⌥N, ⌃⌥⇧N or ⌃⌥⌘N.
  - `NotchHotKey` uses the same Carbon `RegisterEventHotKey` mechanism as the command bar, with its own signature so the two handlers pass each other's presses on.
  - CommandPanel.swift isn't in this stream, so the hotkey code is a sibling rather than shared.
  - Settings shows a message when a combination is taken.

### Focus

Opening, pinning, the shortcut and swipes never make the panel key, so the active app keeps typing focus. The panel stays nonactivating and becomes key only when a text field is clicked (`becomesKeyOnlyIfNeeded`), or when a module calls `acquireInput()`. As a result, Esc and the arrow keys work only after the panel is key.

**New for the clipboard and notes stream (coordinator request):**

- `NotchController.acquireInput()` makes the open panel key for editing without activating Eave. `focusInput()` remains as its 2.5 name.
- `NotchController.releaseInput()` gives key status back after editing without closing the panel. It ends editing (`makeFirstResponder(nil)`), restores `becomesKeyOnlyIfNeeded`, then orders the panel out and straight back with `orderFrontRegardless()`. The occlusion close check ignores the next 0.5 s.

### Drag to open

- **Detection:** global `leftMouseDown`, `leftMouseDragged` and `leftMouseUp` monitors run only while the notch is placed, **Open Shelf when dragging files to the notch** is on and Shelf is visible. They read only the drag pasteboard's change count and, once per drag, its types, never its contents.
- **Opening:** a file drag entering the closed tab, a 340 × 64-point band below the housing, or the panel's frame calls `interaction.fileDragEntered()`. That opens Shelf unpinned.
- **Leaving:** leaving the region, or releasing outside the panel, calls `fileDragExited()`, which collapses the preview. Dropping on the panel keeps it open under the normal hover rules.
- **Backup:** the closed tab's surface is also registered for `.fileURL` as a sensor that never accepts the drop.
- **Hint:** `InteractionActivityProvider` (`eave.interaction`, critical, 72 points) shows "Drop" with a tray symbol while any file drag is under way. It's registered on the shell line of NotchActivityRegistry.swift.

### Appearance and layout

- **Click-through:** panels keep a clear, non-opaque background, and the expanded surface masks its corners, so transparent pixels pass clicks to the window underneath.
- **Floating style:** Classic black, Liquid Glass (the default and the 2.5 look) or Translucent (`.ultraThinMaterial`). It applies only off the hardware notch. All three get an Increase Contrast border.
- **Corner radius:** one value from 4 to 24 points (`NotchCornerRadii`). The default of 12 reproduces 2.5: 12 attached, 21 on the floating panel and 15 on the floating tab, and the tab never exceeds half its height.
- **Landing module:** Automatic (the first module), or a chosen module.
- **Show only when an activity is running:** hides the closed tab unless a live or critical activity or the completion cue shows. Ambient activities such as the deadline count don't count.
  - It's tracked with observation only while the option is on, plus one recheck at the soonest expiry.
  - The shortcut and file drags still open the notch.
- **`NotchController.compactTabVisible` (coordinator request):** observable through `controller.presentation.compactTabVisible`. It's false while the notch is off, unplaced, in a full-screen Space, hidden for an hour, hidden by the option above, occluded, or replaced by the floating panel. Pass `controller.presentation` to a polling provider; it doesn't retain the controller.
- **Settings → Notch:**
  - General: adds **Show only when an activity is running** and **Show Now** while hidden.
  - Interaction sections: Hover, Click, Motion, Gestures and keyboard, and Appearance.
  - Modules: one list with visibility, drag or arrow reordering, an "Opens first" chip and each module's size.
  - Expanded panel size: a module picker with width and height sliders. A slider saves a custom size only when moved, and **Use Automatic Size** and **Reset All** clear them. The footer explains automatic sizing and the safe-area limit.

Hardware-notch geometry, external and unnotched displays, full-screen hiding, the camera module and its indicator, the display-clock rule and module resizing work as before.

## Tests

`Tests/EavePhaseZeroTests/NotchInteractionTests.swift`, 31 tests in 4 suites:

- **`NotchInteractionMachineTests`:**
  - hover, then peek with a haptic, then expand
  - peeking off; hover off; a cancelled dwell
  - a peek collapses on exit even with collapse on exit off
  - the grace period, and reopening during a collapse
  - pinned panels ignore exits and outside clicks; the outside-click toggle
  - click to close and hover suppression
  - press and hold, the consumed release, and a short press
  - Esc, swipes, the shortcut, pin and open
  - stale timers, reset, and timing clamps
- **`NotchGestureTests`:** swipe recognition, finger direction under both scrolling settings, and module navigation by arrows, digits, swipes and the wheel.
- **`NotchShellGeometryTests`:** proximity steps, tab growth in every attachment, morph rules, the peek fraction and corner radii.
- **`NotchSpringTests`:** Smooth matches 2.5 exactly, every preset is monotonic and ends at 1, and presets and speed order the durations.

`./scripts/test.sh`: 360 tests pass. `./scripts/build.sh`: the ad-hoc Release build succeeds with no warnings on Swift 6.4. The app wasn't launched.

**Gallery surfaces for the coordinator to add:** `notchSurface("notch-focus-detached", model: running, module: .focus, attachment: .detached)`, which needs an `attachment` parameter on `notchSurface`, and `Surface(name: "notch-settings", width: 605, height: 3400, defaults: standard, content: { AnyView(NotchSettingsView(settings: notch)) })`.

## Manual checks

1. **Approach and peek:** on the built-in display, move slowly toward the tab.
   - The tab should grow a little and smoothly.
   - Resting on it should peek with a light trackpad tap. Keep a finger on the trackpad to feel it.
   - Staying should expand smoothly from the peek with no jump.
   - Leave during the peek and during the collapse.
2. **Timing:** set the hover delay to 0 and 1 s and the closing delay to 2 s, try each spring and speed, then turn **Animate changes** off and Reduce Motion on. Both of those should be instant.
3. **Pin and dismiss:**
   - Click to pin, then check the pin button's look and its VoiceOver value.
   - Click in another app while the notch is pinned (it should stay) and while it's hovering (it should close).
   - Press and hold the tab.
   - Right-click and try each quick action, especially Notch Settings… opening in front, and Hide for 1 Hour followed by **Show Now**.
4. **Gestures and keys:**
   - With natural scrolling on and then off: swipe down on the tab, swipe up, swipe sideways on the panel, and use a mouse wheel over the strip.
   - Lists inside modules should still scroll.
   - Click a text field (Tasks capture), then try ←, →, ⌘1 to ⌘9 and Esc.
   - Choose ⌃⌥N, press it from another app, and confirm that app keeps typing focus.
5. **Focus:** pin the notch while typing in another app. Typing should still go to that app.
6. **Drag to open:**
   - Drag a file from Finder toward the notch. The tab should show "Drop", then Shelf should open.
   - Drop on Shelf (it stays open). Then drag away without dropping (it collapses).
   - Repeat with Shelf hidden, and with the toggle off.
7. **Click-through:** click just outside the open panel's rounded bottom corners and beside the closed tab. Clicks should reach the window or menu bar underneath.
8. **Appearance:** on an external display, try all three styles and corner radii 4 and 24 in light and dark, and under Increase Contrast and Reduce Transparency. The attached panel should stay black.
9. **Show only when an activity is running:** with no timer, the tab should be gone. Start a timer and it should appear. The shortcut should still open the notch.
10. **Regression:** check external and unnotched displays, full-screen hiding, the Camera module and its indicator, corner resizing and the compact timer digits.
11. **Haptics and VoiceOver:** confirm the haptic toggle works, and that settings sliders announce their values.
