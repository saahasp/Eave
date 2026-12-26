# 0007 · Focus history

Accepted December 14, 2026. Extends [0005](0005-daily-focus-and-sizing.md), which asked that future history consume committed interval IDs and completion reasons.

## Context

Eave 2.2 will analyze focus time and nudge toward deadlines. It needs weeks of real interval data, so collection starts in 2.1.1 before any history UI exists. All local state currently lives in one validated JSON snapshot row next to a one-row Google outbox at schema v2. An unbounded, append-only log does not belong in that snapshot. Rewriting the snapshot would grow every timer save, and the concurrent-write comparison would compare the whole history.

## Decision

### Storage

Schema v3 adds a `focus_intervals` table to the existing `local.sqlite3`. History lives in the same database and transaction as the timer, so an interval and the timer transition that ended it commit or roll back together. One row describes one finished focus or break interval:

| Column | Meaning |
| --- | --- |
| `interval_id` TEXT PRIMARY KEY | The interval's session UUID from the timer |
| `mode`, `kind` | `focus` or `pomodoro`; `focus`, `shortBreak` or `longBreak` |
| `reason` | `elapsed`, `manual`, `skipped` or `interrupted` |
| `round` | Pomodoro round, 1 for ordinary focus |
| `started_at` | Wall time when the interval first ran. Null when it started before 2.1.1 |
| `ended_at` | Wall time of the transition that ended it |
| `planned_seconds`, `active_seconds` | Planned length, and the time it actually ran |
| `recovered` | 1 when the end was committed at least 5 seconds after it happened (launch, wake or late reconciliation) |
| `task_connection`, `task_list`, `task_id`, `title` | The linked Google Tasks reference and the title captured at session start, on focus intervals only |

The table has an index on `ended_at` for day ranges and a partial index on `(task_connection, task_list, task_id, ended_at)` where a task is linked. An interval belongs to the civil day in which it ended. Times are stored as Unix seconds.

The primary key is the key that guarantees each interval is recorded only once. Each interval already has a unique session UUID: a manual start, a restarted interval and each automatic Pomodoro successor (derived from its predecessor per ADR 0005) all get a new one. Inserts use `INSERT OR IGNORE`, so the first committed record for an ID wins and repeating it is a no-op.

### Recording

The domain derives history from the transition being committed, so it covers every surface. The workspace, menu bar, notch, command bar, expiry alarm, launch and wake all reach the same serialized `applyChange`. For each save, the model compares the timer before the save, any intervals completed while settling automatic boundaries, and the timer after the user's operation:

- **elapsed**: the interval reached its deadline. This includes each automatic Pomodoro boundary settled at launch or wake. Active time is the planned length.
- **manual**: the user finished early. Active time is the running time so far.
- **skipped**: the user skipped a Pomodoro interval. Active time is the running time so far.
- **interrupted**: a running or paused interval was discarded by reset, restart, a replacing quick timer or restarting the cycle. It is recorded only if more than zero seconds ran. A paused interval that is never resolved stays unrecorded until it is.

Active time comes from the timer's own remaining time, so paused time is excluded. Continuous time while the timer runs and the Mac sleeps is included, matching what the timer shows. `FocusCompletionReason` keeps its existing three cases. History uses its own reason type, which adds `interrupted`, so existing snapshots decode unchanged.

### Linked tasks

The timer keeps the existing list and task IDs and adds an optional Google Tasks connection UUID captured at start. The title is the session objective captured at start: the task's title when linked, or the reviewed capture text. It is stored on the row, so history remains readable after the task is renamed, completed or deleted in Google. Eave never writes history to Google.

### Recovery

Recovery records only the transitions the timer already commits per ADR 0005: a deadline that passed, plus automatic successors up to the first manual boundary. It never extrapolates beyond them. A completed interval found at launch was recorded when it completed, so no row is derived from it again. Each recovered row uses the committed deadline as `ended_at` and is marked `recovered`, so 2.2 can treat time the app did not observe live differently. A failed or rejected save records nothing, and the next attempt derives the same interval IDs.

### Retention

History is kept indefinitely on this Mac, inside the sandbox container. **Settings → Focus → Delete Focus History** removes all rows after confirmation. Disconnecting Google does not delete focus history. Task references are inert identifiers and titles.

### Rollback

A 2.1.0 binary opening a v3 database throws `unsupportedSchema(3)` before reading or writing anything. It shows its storage error, and the timer, countdowns, plans, study settings and pending Google outbox stay unavailable in that build. Google read caches are separate files and remain readable. Nothing is lost or modified: reinstalling 2.1.1 or later resumes from the same state.

Eave does not keep an automatic v2 copy. Restoring an older copy could revive Google outbox entries that were already dispatched and replay them. The supported rollback is to reinstall 2.1.1 or later. Future versions keep the same rule: a database newer than the binary fails closed.

## Alternatives and consequences

- **Rows in the JSON snapshot:** rejected, because the snapshot is rewritten and compared on every save and would grow without bound.
- **A separate history database:** rejected, because it would lose the single transaction with the timer transition and could double-record or miss intervals after a crash.
- **Keeping `user_version` at 2 so 2.1.0 could still open the database:** rejected. It hides a schema change from version checks, and a 2.1.0 build would silently stop recording.
- **Recording live interval starts:** deferred. Only finished intervals carry analytic value, and in-progress state is already in the snapshot.

The 2.1.1 store exposes reads by day range and by task reference, and a delete-all. No other UI is added until 2.2.
