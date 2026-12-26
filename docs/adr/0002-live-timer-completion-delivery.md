# 0002 · Live timer completion delivery

Status: Accepted
Date: 2026-12-03

## Context

The timer already reconciles and persists completion centrally. Its foreground sound and system notification were selected separately. A collapsed notch now needs a short visual cue and one sound even when Today is closed.

## Decision

The productivity model publishes one transient cue after it commits a fresh natural completion. The notch renders it within its current surface and preserves the selected module. Recovery, stop and skip do not create a cue. When Pomodoro advances, the cue identifies the phase that follows while the shared timer shows the new interval.

An interval's successfully scheduled audible notification owns sound delivery. macOS can play it in the background, including while Eave is closed. For foreground delivery, Eave uses the chosen Focus sound and asks Notification Center to show the banner without additional sound. When no audible notification was scheduled, the shared model plays the chosen sound at live expiry through the current system output. The notification and local paths share the session identifier. The notch has no audio player.

## Alternatives considered

- Let each surface play a sound when its timer reaches zero. This would produce duplicates and could miss completion while the surface is hidden.
- Make every scheduled notification silent. That would lose the existing background sound after Eave quits or sleeps.

## Consequences

The cue is transient presentation state. It neither changes the persisted timer nor replays on restoration. Background notifications retain the existing macOS alert sound. Live playback inherits the output device, mute and volume from macOS.

See [0005](0005-daily-focus-and-sizing.md) for automatic successor scheduling and recovery.
