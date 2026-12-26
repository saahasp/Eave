# 0030 · Guided tour: coach marks on the real screen

Status: Accepted. Date: 2026-12-26, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md) for the notch controller, [0022](0022-island-notch.md) for the island's geometry and [0027](0027-first-run-setup.md) for first-run setup.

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

`EaveDomain/GuidedTour.swift` holds the plan, the auto-advance rules and the geometry, all pure and tested. The app resolves targets from `NotchController.tourPlacement` (the live `NotchGeometry` and its screen, nil while unplaced) and `NotchPresentation`:

1. **This is your notch.** The housing. Advances when the island opens.
2. **Click to keep it open.** The housing, or the open panel. Advances when it is pinned.
3. **Switch modules.** The open panel's module strip, or the housing while closed. Advances on a change of module.
4. **Live activities.** The ears beside the housing.
5. **The command bar.** A centered card with the shortcut as animated keycaps and **Open It for Me**. Advances when `CommandPanelController.isShowing` turns true.
6. **Menu bar and Today.** The Eave status item when it can be told apart among the app's own windows by shape (a small, visible, non-panel window flush with the top of the screen, no taller than the menu bar), otherwise the menu bar's trailing area. **Open Today** opens the Today window.
7. **You're ready.** Finish.

A trigger fires only on a change made after its step appears, never on the state the step found. Without a notched display the notch steps point at the floating tab. With the notch off or unplaceable, the tour starts with **Turn on the notch** (which sets `notch.enabled`, and `notch.external` when no display has a housing, only on that button press) and skips steps 2–4; turning it on replans in place. The plan follows settings and the connected displays, not momentary placement, so a full-screen Space doesn't change it.

### Robustness

Display changes rebuild the panels; Space, full-screen, wake and accessibility-option changes re-resolve targets. Esc, **Skip tour**, a four-minute idle timeout, the session resigning and app termination all end the tour. Ending lets the pointer through at once and removes the panels after the fade. No new permissions, entitlements, dependencies or network destinations.

## Alternatives considered

- **A separate card window moved with AppKit animations.** Its motion can't stay in step with the SwiftUI arrow; one SwiftUI scene per display morphs both together.
- **Locating the status item through private window classes or the accessibility tree.** Not public, or needs Accessibility permission. The shape heuristic plus a trailing-area fallback is honest about what can be found.
- **A global Esc hot key.** It would steal Esc from every app while the tour runs.

## Consequences

The tour depends on two small hooks: `NotchController.tourPlacement` and `CommandPanelController.isShowing` / `frameOnScreen`. Esc works only while the card's panel is key; after the person clicks into another app, Skip tour and the timeout remain. The render gallery shows every step on a synthetic desktop (`tour-*` surfaces).
