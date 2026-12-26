# 0003 · Horizontal notch panel

Status: Sizing superseded by [0005](0005-daily-focus-and-sizing.md). Closed tab placement superseded in part by [0022](0022-island-notch.md)
Date: 2026-12-03

## Context

The tall expanded panel uses more vertical space than necessary on the built-in display. Switching between modules should preserve a consistent tab strip and pointer path.

## Decision

Automatic sizing uses a shared 440-point expanded width and a stable top edge, clamped to the display and centered below the housing. Reserve a standard height for Calendar, Countdowns, Music, and Camera. Size Focus by session and editor state, and Tasks by visible row count with a bounded scrolling region. The capture editor receives deliberate extra height. The compact Now Playing row receives its own allowance when present. Timer ticks and metadata changes that leave these layout inputs unchanged do not resize the panel.

Dragging either bottom corner opts into one custom size for every module. Store the preferred dimensions on release in local notch settings. Clamp only the displayed frame when display space changes. Keep the top edge and horizontal center anchored as the corner moves. Pause hover dismissal during the drag, then resume the panel's existing hover or pin behavior. Reset to Automatic Size removes the preference and restores the module heights.

The native grip view owns the drawing, click-through target, and cursor region. Show the grips once the reveal has finished. AppKit delivers the drag to its originating grip through mouse-up, and the controller applies screen-space deltas to the last clamped size. Reversing at a limit takes effect immediately. Escape or a window or display interruption discards the in-progress size.

Keep the compact tab independently anchored and the shared module strip at a fixed position. Focus and Music retain their columns. A completion badge fits in the tab strip. ADR 0001 continues to govern the top-of-screen timer.

## Alternatives considered

- Keep the previous shared 472 × 254 point frame. It left a large empty area beneath idle Focus and short task lists.
- Measure intrinsic content continuously. Track titles, countdown text and timer changes could move the panel edge during interaction.
- Shrink text and mouse targets to preserve the vertical layout. This would make labels and controls harder to use.
- Save a separate size for each module or use native free-moving window resize. A shared size makes tab switches predictable, and centered resizing preserves the route from the notch.

## Consequences

In automatic mode the lower edge can move when switching modules, opening an editor or changing task row count. In custom mode the frame stays the same across those changes and dense content scrolls. Display clamping is temporary and leaves the stored preference intact.
