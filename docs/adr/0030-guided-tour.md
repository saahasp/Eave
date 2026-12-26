# 0030 · Guided tour: coach marks on the real screen

Status: Accepted. Date: 2026-12-26, for Eave 2.6 · Notch Platform; the full walkthrough and click to pin on the open preview revised it on the same date. Builds on [0017](0017-notch-platform.md) for the notch controller, [0022](0022-island-notch.md) for the island's geometry and [0027](0027-first-run-setup.md) for first-run setup.

## Context

Setup ([0027](0027-first-run-setup.md)) turns things on, but it happens in a window. People still have to discover that hovering the camera housing opens Eave, that a click pins it, that the tabs are modules, that the ears are live activities, where the command bar shortcut is, and where the menu bar item lives. These are gestures on the real screen, so the best place to teach them is the real screen.

## Decision

### Entry point

`GuidedTourController` (`Sources/Eave/GuidedTour.swift`) is created once in `ProductivityApp.init` with the app's `NotchController` and `CommandPanelController`, kept by the app delegate and put in the SwiftUI environment of the Today, menu bar extra and setup scenes. `start(onFinish:)` starts or restarts the tour; `end(_:)` ends it. It runs from **Help → Take the Tour**, the menu bar extra's **Take the Tour** row, and setup's "Show me around" through a closure that calls `start`.

### Overlay

- One borderless, non-activating `NSPanel` per display, at one level above `.statusBar`, joining all Spaces and full-screen apps (`.canJoinAllSpaces`, `.fullScreenAuxiliary`, `.stationary`, `.ignoresCycle`). It dims the screen slightly (26 percent, 46 under Increase Contrast) with soft spotlight cut-outs.
- The panels ignore the pointer. The card's display lets its panel take events only while the pointer is over the card, decided from global and local mouse-moved monitors, the island's own technique ([0022](0022-island-notch.md)). The notch, menu bar and windows underneath keep working.
- The card's panel becomes key without activating Eave, so Return is Next and Esc ends the tour. Card buttons are drawn by a custom style so they never turn gray when the panel isn't key.
- The arrow is a cubic Bézier from the card's edge to just short of the target, bowed into one arc. It draws itself in with a trim, its head bobs a few times after each step change, and between steps the same path morphs to the next target. A ring swells once around the target. A step that completes by itself plays a short particle pop, and the last card a short confetti burst. Every motion plays once per step; nothing repeats while the person reads, and nothing animates while the overlay isn't visible.
- Reduce Motion: no drawing, bobbing, pulses or bursts; steps cross-fade. Increase Contrast: a stronger dim, a thicker arrow with a dark halo, and card borders. VoiceOver: each step is announced, the card is one container with a heading, and decorations are hidden.

### Steps and targets

`EaveDomain/GuidedTour.swift` holds the plan, the auto-advance rules and the geometry, all pure and tested. The plan follows `GuidedTourOptions`: the surface, the command bar shortcut, the modules in the open notch's strip, and the person's **Expand on hover**, **Expand and pin on click**, **Swipe and scroll gestures** and **Press and hold to expand** settings. The app resolves targets from `NotchController.tourPlacement` (the live `NotchGeometry` and its screen, nil while unplaced) and `NotchPresentation`. On an island with every module shown the tour runs:

1. **This is your notch.** The housing. Advances when the notch opens. The copy asks for the gesture the settings allow: hover, else a click, else a two-finger swipe down, else press and hold, else Show Me.
2. **Click to keep it open.** The open panel. Advances when it is pinned. With **Expand and pin on click** off it says and points at the pin button instead. Left out when hover is off and click is on, because that click already opened the notch pinned.
3. **One step per visible module**, in strip order (Focus, Tasks, Calendar, Countdowns, Music, Camera, Shelf, Clipboard, Notes, System, Agents, only those shown). Each points at that module's icon with one sentence about it. Entering the step opens the notch pinned and switches to the module, so Next walks through the strip. Clicking another icon jumps to that module's step. Camera is the exception: the tour never switches to it, because that turns the camera on; its card asks the person to click it.
4. **The pin**, **Notch settings** and **Close it**: the header's pin, gear and collapse buttons. Close it advances when the notch closes.
5. **Live activities.** The ears beside the housing (or the floating tab), with the notch closed. The card draws a small notch whose ears grow out with a timer, so the step shows an activity even when none is running. It never waits for one.
6. **The command bar.** A centered card with the shortcut as animated keycaps and **Open It for Me**. Advances when `CommandPanelController.isShowing` turns true.
7. **Eave in the menu bar.** The Eave status item when it can be told apart among the app's own windows by shape (a small, visible, non-panel window flush with the top of the screen, no taller than the menu bar), otherwise the menu bar's trailing area. **Open Today** opens the Today window.
8. **Settings.** The same item: choose Settings from it, or press ⌘, in Eave.
9. **You're all set.** Finish.

The card shows "3 of 21" and a slim progress bar (dots don't fit 20-odd steps), Back and Next on every step, and **Skip tour**; Esc ends it. Every step that waits for a gesture also has **Show Me**, which does the gesture for the person (opens the notch as a preview, or pins it), and Next always moves on, so no step can strand anyone. Show Me and the hint disappear once the step's condition holds.

A trigger fires only on a change made after its step appears, never on the state the step found. When a step completes by itself and the next step's condition already holds (a click on the closed notch opened it pinned before the hover delay), that step is passed over too. Without a notched display the notch steps point at the floating tab. With the notch off or unplaceable, the tour starts with **Turn on the notch** (which sets `notch.enabled`, and `notch.external` when no display has a housing, only on that button press) and skips every notch step; turning it on replans in place. Replanning (a module shown or hidden, a setting changed, a display added) keeps the current step when the new plan has it, else moves to the first step that came after it. The plan follows settings and the connected displays, not momentary placement, so a full-screen Space doesn't change it.

`GuidedTourHeader` computes where the open panel's icons and buttons sit from the panel's frame, the housing and the number of modules. It mirrors `NotchContent`'s header layout (26-point tabs 14 apart, narrowed when crowded; 30-point buttons 4 apart; in the housing band's ears when they fit, else a row below it), so a change there needs the same change here; the `tour-3-*` and `tour-4-*` gallery renders draw the real open panel under the marks to catch drift.

### Driving the notch

Each card says what the notch should do while it shows (`GuidedTourNotchNeed`): nothing, open and pinned on a module, or closed. The controller applies it once when the step appears. When the tour ends for any reason it puts the notch back if it opened or pinned it: closed if it was closed when the tour started, else on its module with its pin as it was. A notch the person already closed stays closed. The tour changes no settings except through **Turn On Notch**.

### Click to pin on the open preview

The notch used to pin only from a click on the closed tab or on a button (a module icon, the pin). With hover on, the notch is already open as a preview by the time the person clicks, so a click on the panel itself did nothing, and the pin step looked broken. `NotchController.handlePress` now remembers a left press that begins on an open, unpinned panel while **Expand and pin on click** is on, and pins it when the press ends, after the click has reached whatever it landed on; if that was the pin, collapse or a module icon, the panel is already pinned or closed and nothing more happens. This applies outside the tour too: clicking anywhere on a hover preview keeps it open, the same as clicking the closed notch.

### Robustness

Display changes rebuild the panels; Space, full-screen, wake and accessibility-option changes re-resolve targets. Esc, **Skip tour**, a four-minute idle timeout, the session resigning and app termination all end the tour. Ending lets the pointer through at once and removes the panels after the fade. No new permissions, entitlements, dependencies or network destinations.

## Alternatives considered

- **A separate card window moved with AppKit animations.** Its motion can't stay in step with the SwiftUI arrow; one SwiftUI scene per display morphs both together.
- **Locating the status item through private window classes or the accessibility tree.** Not public, or needs Accessibility permission. The shape heuristic plus a trailing-area fallback is honest about what can be found.
- **A global Esc hot key.** It would steal Esc from every app while the tour runs.

## Consequences

The tour depends on a few small hooks: `NotchController.tourPlacement`, `show(module:pinned:)`, `setPinned(_:)`, `close()` and `landingModule(forHover:)`, and `CommandPanelController.isShowing` / `frameOnScreen`. The header geometry is duplicated from `NotchContent` and checked by renders, not shared code. Esc works only while the card's panel is key; after the person clicks into another app, Skip tour and the timeout remain. The render gallery shows the steps on a synthetic desktop (`tour-*` surfaces), with the real open panel under the module and button steps.
