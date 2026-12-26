# Always current: background refresh

Stream B of 2.5. Status: implemented and unit-tested. The manual checks below are outstanding. See [ADR 0015](../adr/0015-background-refresh.md).

## What changed

- **Background refresh.** Google Tasks and Calendar keep refreshing while Eave isn't frontmost: every 10 minutes while it's frontmost and every 30 minutes otherwise (30 and 60 minutes in Low Power Mode). Canvas stays hourly either way (every 3 hours in Low Power Mode). Launch and wake refresh what is due whether or not Eave is frontmost. Resigning active no longer cancels anything.
- **Outbox retries.** The Google outbox retry timer runs regardless of activation and still sleeps until the earliest entry's own retry time. Launch dispatches due entries without waiting for activation. `GoogleWrites.deactivate()` is gone.
- **One scheduler.** `RefreshPolicy`, `RefreshBackoff`, `RefreshState`, `RetryAfter` and `ActivationThrottle` (`Sources/EaveDomain/RefreshPolicy.swift`) are pure values. `RefreshScheduler` (`Sources/EavePlatform/RefreshScheduler.swift`) is a `@MainActor` one-shot timer with an injected `RefreshClock`, Low Power Mode probe and jitter source. It replaces the sleep loops in `GoogleConnections`, `CanvasConnection` and `GoogleWrites`. Every timer has a tolerance of 10% of its delay, between 1 s and 5 minutes, and never sleeps for less than 1 s. The backoff numbers are unchanged, except that Canvas failures now add up to 30 s of jitter.
- **Morning summary free time.** `CalendarAvailability.isComplete(_:freshAt:)` (`Sources/EaveDomain/CalendarAvailability.swift`) holds the completeness rule that `GoogleConnections.calendarAvailabilityIsComplete` used inline. `NudgeCoordinator` now judges freshness at the time it plans, not at the future fire time, and builds the agenda with `MorningAgenda.make`. `TodaySchedule` is unchanged: the coordinator still uses it for the day's events, busy time and planned blocks, but not for `canOfferAvailability` or `gaps`. The coordinator also reconciles 60 and 15 minutes before the morning time and, at those boundaries, asks the calendars to refresh when their last attempt is over 10 minutes old (`GoogleConnections.refreshCalendars(olderThan:)`, backoff still applies). The landed sync changes an observed input, which re-plans.
- **Activation storm.** `applicationDidBecomeActive` reconciles (timer re-anchor, focus notification sync, notification status, nudge planning) at most once per 60 s, through `ActivationThrottle`. A wall clock jump (compared against `ContinuousClock`, which counts sleep) or a time zone change bypasses it. Inside the window, activation only re-reads the notification permission, so returning from System Settings still updates it. Wake, `NSSystemClockDidChange` and a new `NSSystemTimeZoneDidChange` observer always reconcile and restart the window. Activation still switches refresh to the active cadence at once.
- **Off the cooperative pool.** `PlayerAutomation` (notch music) is an actor whose executor is a dedicated utility `DispatchSerialQueue`, so the 1.5 s AppleEvent sends and `AEDeterminePermissionToAutomateTarget` no longer block a shared pool thread. `GoogleReadClient.pull` and `CanvasFeedClient.fetch` are `@concurrent`. They already ran off the main actor in Swift 6 mode. The attribute keeps them there if the package adopts nonisolated-nonsending defaults.

## Tests added

`Tests/EavePhaseZeroTests/RefreshSchedulerTests.swift`, 19 tests in 4 suites:

- **`RefreshPolicyTests`**: backoff doubling, cap, jitter bounds and the `Retry-After` floor; `Retry-After` as seconds or an HTTP date; the cadence table, including that background refresh is never faster than the frontmost cadence; tolerance bounds; due, blocked and cleared retry state.
- **`RefreshSchedulerTests`**: these drive a manual clock. They cover arming for the earliest source with tolerance, the inactive and Low Power cadences, a background timer that keeps firing every 30 minutes with no activation, the 1 s floor for a due source, re-arming and cancellation, and backoff with `Retry-After`.
- **`ActivationThrottleTests`**: the once-a-minute window, bypass on a clock jump or time zone change, and unconditional work restarting the window.
- **`CalendarAvailabilityTests`**: a sync ten minutes before planning counts as fresh for a summary that fires the next morning, and the old fire-time check rejects it. Also covered: incomplete, failed, unrestored and consent-needing accounts, and the morning agenda's free minutes and first event before noon.

The full suite passes, 273 tests in 23 suites, and `./scripts/build.sh` builds with no warnings on Swift 6.4.4. The signed Xcode build wasn't run here.

## Manual checks

1. **Background Tasks refresh.** Leave Eave in the background, using only the notch. Complete a task on the phone. It should leave the notch within about 30 minutes (up to about 33 with timer tolerance), without clicking into Eave.
2. **Wake.** Sleep the Mac for over 30 minutes and complete a task on the phone meanwhile. After waking, without activating Eave, the task should leave the notch within a minute or so.
3. **Low Power Mode.** Turn Low Power Mode on and leave Eave in the background. Google should refresh about hourly, judging by the last-sync time Eave shows for Google. Frontmost, it should refresh about every 30 minutes.
4. **Outbox in the background.** Queue a change to a test task, turn Wi-Fi off, switch to another app, then turn Wi-Fi back on. The change should send within its backoff (at most 30 minutes) without bringing Eave forward.
5. **Morning summary free time.** With Calendar connected and the Mac awake before the morning time, the summary should include "… free for study". It should still appear when Eave has been in the background all night.
6. **Activation.** Clicking the notch or menu bar repeatedly should feel no slower. After changing the time zone in System Settings, Today's times and the next nudges should update at once.
7. **Notification permission.** Change Eave's notification permission in System Settings and switch straight back. Settings should show the new state.
8. **Music.** Spotify or Music in the notch should behave as before, including the first-time Automation prompt.

## Open risks

- Inactive refresh adds about three wakeups an hour with one Google account and Canvas. Measure idle energy in Activity Monitor or Instruments, as the roadmap budget asks.
- Low Power Mode is read when a timer is armed and when it fires. Turning it off while a 60-minute timer is armed waits for that timer.
- A morning summary scheduled the night before keeps that night's free-time estimate if the Mac sleeps through the morning boundaries.
- Inside the 60 s activation window, the nudge authorization state in Settings updates on the next reconcile rather than at once.
