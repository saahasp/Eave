# 0022 · Island notch

Status: Accepted. Supersedes the side-attached closed tab in [0003](0003-horizontal-notch-panel.md) and [0017](0017-notch-platform.md).
Date: 2026-12-25

## Context

In 2.6 the closed tab attaches to one side of the camera housing, and the expanded panel opens below the housing as a separate rectangle. It reads as a window parked beside the notch, not as part of the hardware. Popular notch apps (and the iPhone Dynamic Island) instead treat the housing as the core of one black shape that grows outward and downward.

## Decision

On a display with a housing the notch is an **island**: one black shape centered on the housing.

- **Closed.** The island is as tall as the top inset (the housing height) and spans the housing plus a **left ear** and a **right ear**. Nothing draws behind the camera. The island stays symmetric about the housing, so the wider ear sets the extent on both sides. Each ear is capped by the menu bar areas (`auxiliaryTopLeftArea` and `auxiliaryTopRightArea`).
- **Ears.** `NotchIslandLayout` maps the primary activity's leading glyph to the left ear and its value to the right ear, both against the housing. Glyphs and artwork are 20-point squares (artwork rounded), a timer's icon wears a progress ring in the phase color, and its digits are 13-point semibold monospaced in that color, with no progress line. The camera and microphone indicator goes entirely in the right ear, where macOS draws its own privacy dot. A second activity adds only its glyph, on the left (on the right for a right-ear activity), and a "+N" badge at the right ear's outer edge counts the rest. With no activity both ears are 0 and the island hides in the hardware. The idle task badge is no longer drawn, and it stays the island's VoiceOver value.
- **Shape.** The top edge is flush with the screen top. The top corners flare outward with small concave "shoulders" like the hardware notch: 6 points closed, widening to 14 open (19 since "Open panel" below). The bottom corners are 14 points closed (bounded by the island's height) and the radius preference plus 8 points open (at least 24 since "Open panel"). The closed and open states are the same path at different sizes.
- **Opening.** One fixed transparent window sits over the housing, sized for the largest closed and open shapes plus room for overshoot. It moves only when the screen changes or a shape outgrows it, never during an animation. Inside it, SwiftUI animates one black shape on its render loop. Hover opens the full panel in one stage after the activation delay. The peek is now opt-in, behind **Peek before expanding**. Opening is a firm spring (response 0.34 s, damping 0.9) and closing is critically damped (response 0.26 s), both scaled by the Spring preset and speed. As the island opens, its top shoulders widen from 8 to 14 points around the same body and its bottom corners round to the preference plus 8 points, so the panel flows out of the hardware notch. Content is laid out once at its final size and is revealed by the shape's clip, so nothing reflows per frame. The ears fade and shrink toward the housing as the island opens, and the open content fades and scales in from the housing after 0.05 s.
- **Progress.** `NotchPresentation.revealProgress` is 0 when closed and 1 when open or peeking, set at each state change. SwiftUI owns the in-between motion.
- **Peek.** A peek has the full open width and shows 96 points of module below the housing.
- **Expanded.** The panel's top edge is the screen top and it covers the housing. Its height is the module's height plus a housing band of the top inset. Content starts below the band, and the module strip sits beside or below the camera, never under it. Module sizes, resizing and saved custom sizes exclude the band.
- **Proximity.** As the pointer approaches, the island grows symmetrically about the housing center, up to 16 points wider and 8 taller, with a slight bounce.
- **Fallbacks.** Displays without a housing keep the detached floating tab (`Attachment.detached`) and the 2.5 reveal. Reduce Motion and **Animate** off snap the shape with a 0.12 s cross-fade. The `.left` and `.right` attachments are no longer produced and are removed once nothing switches on them.

## Alternatives considered

- Keep the side-attached tab and only refine its animation. This doesn't fix the "beside the notch" feel.
- Resize the window on every display frame (the first island build). The window server doesn't composite per-frame resizes smoothly, the content re-laid out every frame, and two cross-fading windows never read as the hardware notch growing. It was replaced by the fixed window.
- **Clicks through the fixed window.** A large transparent window over the menu bar would steal clicks. The window sets `ignoresMouseEvents` from the pointer against the shape's current target, using global and local mouse-moved monitors, so the menu bar beside the island stays clickable.

## Consequences

The compact layout reports two ear widths instead of one tab width. Without an activity the closed notch shows nothing beside the hardware, so the task count is no longer visible at a glance. Expanded modules lose the housing height from their usable top area. Gallery renders gain island surfaces. Menu bar items hidden by wide ears are the user's tradeoff, and ears are capped by the auxiliary areas.

## Open panel (Atoll style)

Date: 2026-12-25

The open island now follows the look and feel of Atoll's open notch, reimplemented from a written description of its behavior (Atoll is GPL-3.0, so none of its code is used).

- **One width.** Every module opens at the same width, 640 points by default, and only the height changes per module, so a module switch never moves the panel's sides. A module's `NotchModuleLayout.naturalSize` sets only its starting height; its width is ignored. A resize drag (or the width slider in Notch settings) sets one shared open width, saved as `notch.openWidth`, and the module's height, saved per module as before. Widths already saved per module are ignored. The width is still capped by the screen's safe area and is never below `NotchPanelSize.minimumWidth`.
- **Shape.** The open shoulders widen to 19 points (from 14), around the same body. The open bottom corners are 24 points, or the corner radius preference plus 8 when that is larger.
- **Shadow.** While the island is open or the pointer is over it, a black shadow (0.6 opacity, radius 10) is drawn on a separate copy of the silhouette behind the clipped content, so content changes never redraw it. The fixed window keeps 14 points of room on each side and 18 below the largest shape for it. The shadow area passes clicks through like the rest of the window's transparent area, since the window takes events only inside the shape's target.
- **Chrome.** No dividers: sections are separated by space. The module strip becomes a tab bar of bare SF Symbols (gray, white when selected), 24 points apart and 26 tall, with one capsule behind the selected glyph that moves between tabs. It sits in the housing band's left ear when it fits there and in a row below the band otherwise. The right ear holds the completion cue, then pin, settings and collapse as 30-point clear buttons that show a gray capsule under the pointer. Content is inset 26 points from the panel's sides and 12 from its bottom; the resize grips stay in the bottom corners.
- **Motion.** Opening, the content focuses in: it fades in from a 30-point blur and moves down slightly, and the header follows 0.1 s later. Switching modules slides the new module in from the trailing edge when moving forward in the strip's order, from the leading edge when moving back, with a fade, over 0.3 s. Reduce Motion and **Animate** off keep a plain cross-fade.
- Focus rings, Increase Contrast borders, VoiceOver labels and the module strip's scroll-to-switch region are kept. Shared tokens for modules (text levels, fills, fonts and the icon button style) are in `NotchStyle.swift`.
