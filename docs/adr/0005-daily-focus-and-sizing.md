# 0005 · Daily focus and panel sizing

Accepted 2026-12-13. This supersedes [0003](0003-horizontal-notch-panel.md) for sizing and extends [0002](0002-live-timer-completion-delivery.md) for recovery.

A transient completion cue alone loses the next action. Keep the completed interval in SQLite until acknowledged or advanced. Derive phase, action, progress and notification text from the timer. New and reset profiles automatically run breaks and wait for focus. Preserve explicit flags. Resolve automatic intervals from the prior deadline through the first manual boundary or final break. Use stable successor identities so Notification Center can schedule those same boundaries before suspension. No replay of missed cues or inferred work beyond an authorized transition. Keep one sound owner per interval and retain the background system alert fallback.

A single size forces a mirror into a timer strip. Store module overrides in local preferences. Migrate the old size once to Focus, the default landing module, retaining the original key for rollback. Automatic sizing controls the rest. Interpolate clamped dimensions about the top center and interrupt on direct manipulation. Camera stays opt-in, video-only and stops on departure. No provider, entitlement or credential changes.

Independent timers or view-owned history would duplicate transitions. Future history should consume committed interval IDs and completion reasons. Planning and launcher commands must use the same serialized model and provider permissions.
