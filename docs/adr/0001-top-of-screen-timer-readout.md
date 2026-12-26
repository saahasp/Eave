# 0001 · Notch timer ownership and menu bar fallback

Status: Accepted
Date: 2026-12-02

## Context

Eave has one Focus timer whose remaining time can appear in Today, the compact notch, and the menu bar item. The notch and menu bar could show identical digits beside each other during running and paused sessions. Users still need a clickable menu bar item and a time readout when the notch cannot provide one.

## Decision

The compact notch owns the persistent top-of-screen countdown while it displays a running or paused session. Its controller combines the notch timer preference and session phase with the compact panel's window visibility and occlusion state. It publishes that transient presentation state to the shared productivity model. The expanded notch is a temporary set of controls and does not claim the persistent readout.

The menu bar shows its icon while the compact notch owns the readout. It falls back to the digits when its existing time preference is enabled and the compact readout is unavailable. The same menu bar item opens the Focus controls in either state. The shared timer, storage, and notification logic remain independent of presentation ownership.

## Alternatives considered

- Show both readouts whenever their preferences are enabled. This keeps each surface independent at the cost of duplicated information.
- Hide menu bar digits whenever the notch feature is enabled. This is simple but loses the fallback when the notch is hidden, unavailable, or has its timer readout turned off.
- Offer another preference for selecting a primary surface. This gives users another control and makes them manage a handoff the app can infer from visibility.

## Consequences

Visibility changes can resize the menu bar item as it switches between icon and time. The notch controller reports visibility when window or preference state changes, so users retain access to the timer when the compact panel is absent. No saved preferences or session records need to change.
