# 0004 · Notch task summary and capture

Status: Accepted
Date: 2026-12-03

## Context

The compact notch has an idle slot. The expanded Tasks module already separates open Google Tasks due today from overdue work and uses explicit list-level write authorization.

## Decision

Use the idle slot for open tasks due today from the same enabled Google Tasks lists. Show a checkmark for a known zero and a neutral Eave mark when data is unavailable. Preserve existing priority for completion, the timer, and a configured calendar preview. ADR 0001 still governs the timer readout handoff.

Capture defaults to Today and offers No due date. Resolve Today in the local timezone at submission and send a date-only value through the existing authorized outbox. Keep the badge and task group on the same synced projection. The existing refresh after a write brings newly saved or completed tasks into the count.

## Alternatives considered

- Count overdue and current items together. This would hide the existing distinction between today's workload and past due work.
- Display zero before task data loads. This would present an unknown count as completed work.
- Update the badge from an independent optimistic counter. This could diverge from the Tasks group during retries and provider reconciliation.

## Consequences

The local date can change the count without a provider request. Offline capture retains the date chosen at submission. Its effect becomes visible once the existing write and read reconciliation reflects it.
