# 0015 · Background refresh and one refresh scheduler

Accepted December 23, 2026. Amends the sync contract in [architecture.md](../architecture.md#sync-contract) and the refresh cadence in [0008](0008-canvas-calendar-feed.md). Builds on [0010](0010-deadline-nudges.md) for the morning summary.

## Context

People mostly reach Eave through the notch and the menu bar. Neither activates the app, so `NSApp.isActive` is false for most of the day. Before 2.5, resigning active cancelled automatic Google and Canvas refresh and the outbox retry timer, and wake refreshed only when Eave was frontmost. The result:

- A task completed on the phone could stay in the notch for hours.
- A queued Google write that hit a transient failure wasn't retried until the next activation, even though its backoff had expired.
- The morning summary never offered free study time. It was planned about an hour before the morning time, and calendar availability was judged against the future fire time. Availability needs a calendar sync younger than 30 minutes, so the snapshot always looked stale.

Each of the three loops (Google, Canvas, outbox) had its own sleep task and its own backoff arithmetic.

## Decision

### Cadence

Automatic refresh runs whether or not Eave is frontmost, at a lower rate while it isn't.

| Source | Active | Inactive | Low Power Mode (active / inactive) | Backoff |
| --- | --- | --- | --- | --- |
| Google Tasks and Calendar, each account | 10 min | 30 min | 30 min / 60 min | 30 s doubling to 16 min, +0–10 s jitter |
| Canvas feed | 60 min | 60 min | 3 h / 3 h | 5 min doubling to 6 h, +0–30 s jitter |
| Google outbox | Each entry's own retry time | Same | Same | 30 s doubling to 30 min, +0–8 s jitter |

- **Triggers.** Launch, activation, wake and the timer all ask for a refresh *when due*: the interval for the current mode has passed since the last attempt, or a failure's retry time has passed. Wake no longer requires Eave to be frontmost. Manual refresh and reconnect still run at once. A Google manual refresh during backoff still explains when it can retry.
- **Backoff.** Transient failures (offline, timeouts, 429, 5xx) back off exponentially with jitter, capped. `Retry-After`, as seconds or an HTTP date, sets a floor on the delay. A success clears the backoff.
- **Outbox.** The outbox retry timer runs regardless of activation. It still sleeps until the earliest pending entry's own retry time, which already carries the backoff and `Retry-After`. Launch dispatches due entries without waiting for activation. Authorization recovery, a paused queue and a pending reconnect still stop the timer.
- **Timers.** Each owner arms one one-shot timer for its next due time, never a periodic tick. The timer carries a tolerance of 10% of the delay, between 1 s and 5 minutes, so the system can coalesce wakeups. Low Power Mode is read when the timer is armed and again when it fires.

### One scheduler

`RefreshPolicy`, `RefreshBackoff`, `RefreshState` and `RetryAfter` in `EaveDomain` hold the cadence, the backoff arithmetic and the per-source bookkeeping as pure values. `RefreshScheduler` in `EavePlatform` is a `@MainActor` one-shot timer with an injected `RefreshClock`, a Low Power Mode probe and a jitter source. `GoogleConnections`, `CanvasConnection` and `GoogleWrites` each own one scheduler and replace their hand-rolled sleep loops with it. Tests use a manual clock.

### Morning summary

`CalendarAvailability` in `EaveDomain` makes the completeness decision: every visible account is restored, connected without an error or a consent request, covers the day, and synced within 30 minutes of a **freshness reference**. Today and the notch use the current time as both the reference and the evaluated moment, unchanged. The morning summary evaluates the morning fire time, but judges freshness at the time of planning, because its content is fixed when it's scheduled. Free minutes come from the study window and busy time of that day.

The coordinator already re-plans when a calendar snapshot changes, so a sync that lands before the morning time updates the summary. It now also asks the Google calendars to refresh, when their last attempt is more than 10 minutes old, at its prepare-for-morning boundaries: 60 and 15 minutes before the morning time.

### Activation

Activation-triggered reconciliation (timer re-anchor, focus notification sync, notification status, nudge planning) runs at most once per 60 s. A change to the wall clock (detected against a continuous clock that includes sleep) or the time zone bypasses the limit. Wake, `NSSystemClockDidChange` and the new `NSSystemTimeZoneDidChange` observer always reconcile and restart the 60 s window. Activation still switches refresh to the active cadence at once.

## Alternatives considered

- **Background refresh only on wake.** It leaves the notch stale for a whole working session when the Mac doesn't sleep.
- **The active cadence everywhere.** It would triple the inactive wakeups for a surface that is glanced at, not watched.
- **`NSBackgroundActivityScheduler`.** It suits deferrable maintenance and can postpone work for a long time under load. A visible notch needs a bounded delay, and the app is already running.
- **A push channel.** Google Tasks has no push API, and Calendar push needs a public HTTPS endpoint.

## Consequences

- With Google Tasks, one Calendar account and Canvas connected, an idle Mac with Eave in the background wakes for refresh about three times an hour: twice for Google (Tasks and Calendar share one timer) and once for Canvas. Low Power Mode halves the Google rate and cuts Canvas to every 3 hours. Each additional Calendar account adds its own timer. Tolerance lets the system coalesce them, and there are no 1 s timers.
- Inactive network use rises modestly. Tasks reuses its overlapping watermark, Calendar its cursor, and Canvas sends conditional headers when a server provides validators.
- Pending Google writes now dispatch while Eave is in the background. Every authorization and conditional-write check is unchanged.
- No schema, entitlement, dependency or provider ownership changes.
