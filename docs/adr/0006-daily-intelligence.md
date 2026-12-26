# 0006 · Daily Intelligence

Accepted December 13, 2026. Amended by [0009](0009-deadline-presentation-and-today-focus.md) for Now and Next and the Today priorities, and by [0014](0014-plan-my-day.md) for Canvas plan references.

## Context

Daily planning needs a shared schedule and task context. The command bar must work after closing the main window, with the same timer and write authorization as the workspace.

## Decision

Use the existing transactional productivity snapshot with an optional plan field for older data. Plans hold connection-scoped task references and absolute study intervals grouped by the selected civil day. New days start clean and offer deliberate carryover for resolved unfinished priorities. Compute open intervals from the union of blocking visible commitments and planned sessions. Treat blocking all-day events as covering the civil day, and use fresh calendar coverage before offering windows. Revalidate on save and flag later overlaps. Planning writes only to local storage.

Register a single configurable combination using HIToolbox’s public RegisterEventHotKey and an application-scoped hotkey handler. Keep the AppKit panel on the main actor with local key routing while open. The shortcut can be disabled. A failed replacement preserves a working shortcut. Menu bar access remains available when registration fails. Store only fixed command identifiers in recents.

Use a deterministic English grammar with an injected calendar and clock. Preserve uncertain input in review, require an explicit authorized destination, and use the existing serialized focus controller, Google outbox and approved EventKit write path. Google Tasks stores civil dates. A parsed task time requires explicit resolution, with a notes option. Command recents contain no captured text or record identifiers.

## Alternatives and consequences

A system-wide event monitor would require a broader input boundary. A separate timer or outbox would duplicate recovery behavior. External calendar inserts would make local planning dependent on write permission and network availability. Stale calendar views stay readable while availability is withheld. Capture supports a documented deterministic vocabulary and leaves unfamiliar dates for review.
