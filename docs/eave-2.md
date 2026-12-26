# Eave 2.0 · Daily experience

Baseline on December 13, 2026. The signed installed copy reports 0.0.1 (1). Reviewed the completed Focus screen and Today controls. See ADR 0005 for recovery and migration. Initial shell signing probe blocked by Xcode cache access.

## Follow-up roadmap

1. [Eave 2.1](eave-2.1.md) introduced daily planning, a command launcher, and capture review.
2. Record local focus history by interval ID. Separate skipped, interrupted and elapsed sessions in analytics. Use plan context for opt-in notch suggestions and deduplicated proactive notifications.
3. Bring Canvas deadlines and internship application follow-ups into daily planning. Keep application stages local and preserve source links.
4. Add scoped Gmail, Obsidian and GitHub adapters individually. Offer local AI over explicitly selected content with review before writes.

## Implementation and verification

The baseline visual review used a separate readiness build. The old installed bundle failed to launch directly. Xcode built EaveDev 2.0.0 (2) on My Mac. Its embedded Apple Development leaf certificate and signed entitlement bytes match the installed copy. The new bundle launched by exact path with prior data and settings. The test did not edit provider records.

- 36 focused tests passed with the ProductivityTests and NotchAgendaTests filters. The checks cover automatic recovery, stable scheduling through 24 boundaries, mute choices, manual waits, migration, interpolation, hover logic and drag limits.
- Live on the signed build, a one-minute focus started a one-minute short break. Relaunch during the break preserved its deadline. The notch highlighted completion and waited for manual input. Start focus advanced to round two. Verified 02:05:00 expanded and 02:04:55 paused compact, Escape, keyboard starts, pause and resume. Restored 25/5/15, four rounds, both pre-existing manual switches and ordinary one-minute Focus. Notifications remained enabled.
- Visited all six pinned tabs. Camera exposed active Fit and Mirror controls at 512 × 486 pt. Switching away restored Focus at approximately 424 × 186. A right grip drag changed Countdowns from 420 × 192 to 464 × 208. This survived tab changes and relaunch. Resetting only Countdowns retained the original Focus override.
- Outstanding live checks include physical sleep, hover-only dragging, left grip, full animation smoothness, Reduce Motion, VoiceOver, menu bar fallback, actual sound and banner counts, long-break expiry, camera framing and hardware indicator shutdown. No volume or mute changes.

The final signed build also reached ordinary one-minute Focus completion naturally. Xcode and temporary app processes were closed. The staged bundle matches the Xcode product byte for byte. The existing installer stopped at strict certificate verification with CSSMERR_TP_NOT_TRUSTED in the restricted shell. The installed copy remains build 1. Run the following in a normal Mac Terminal with Eave closed. Keep all validation gates intact.

```sh
cd /path/to/Eave &&
./scripts/install-development.sh --from-built "$PWD/.build/eave-2/Eave.app" &&
open "$HOME/Applications/Eave.app"
```
