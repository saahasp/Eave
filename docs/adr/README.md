# Architecture decision records

| Record | Decision | Status |
| --- | --- | --- |
| [0001](0001-top-of-screen-timer-readout.md) | Notch timer ownership and menu bar fallback | Accepted |
| [0002](0002-live-timer-completion-delivery.md) | Live timer completion delivery | Accepted |
| [0003](0003-horizontal-notch-panel.md) | Horizontal notch panel | Sizing superseded by 0005, closed tab placement superseded in part by 0022 |
| [0004](0004-notch-task-summary-and-capture.md) | Notch task summary and capture | Accepted |
| [0005](0005-daily-focus-and-sizing.md) | Daily focus and panel sizing | Accepted |
| [0006](0006-daily-intelligence.md) | Daily planning, global shortcut and local capture | Accepted, Today presentation amended by 0009 |
| [0007](0007-focus-history.md) | Focus history in schema v3 | Accepted |
| [0008](0008-canvas-calendar-feed.md) | Canvas calendar feed and schema v4 | Accepted, past-due policy amended by 0009, links and course ID by 0010, refresh cadence by 0015 |
| [0009](0009-deadline-presentation-and-today-focus.md) | Deadline presentation and Today focus | Accepted, Up next ranking amended by 0014 |
| [0010](0010-deadline-nudges.md) | Deadline nudges, Canvas direct links and schema v5 | Accepted |
| [0011](0011-focus-insights.md) | Weekly focus insights by day, course and task | Accepted |
| [0012](0012-session-extension.md) | Session extension and session intent | Accepted |
| [0013](0013-app-intents.md) | App Intents for Shortcuts, Spotlight and Siri | Accepted |
| [0014](0014-plan-my-day.md) | Plan My Day, Canvas plan references, workload outlook and the "No focus yet" ranking | Accepted |
| [0015](0015-background-refresh.md) | Background refresh cadence and one refresh scheduler | Accepted |
| [0016](0016-on-device-daily-brief.md) | On-device daily brief with an optional Apple Intelligence phrasing | Accepted |
| [0017](0017-notch-platform.md) | Notch platform: module files, live activities, migration, permissions and the `eave://` scheme | Accepted, contract extended during integration, closed tab placement superseded in part by 0022 |
| [0018](0018-clipboard-history.md) | Clipboard history, the paste-access rule and the 1-second change check | Accepted |
| [0020](0020-agent-activity-api.md) | Agent activity API over `eave://`, display-only, with Claude Code and Codex hooks | Accepted |
| [0021](0021-weather.md) | Weather from Open-Meteo with approximate location | Accepted |
| [0022](0022-island-notch.md) | Island notch: one black shape centered on the housing that morphs open, with left and right ears | Accepted |
| [0023](0023-notch-peeks.md) | Notch peeks: transient widening of the closed island for events, with a pure queue | Accepted |
| [0024](0024-notch-privacy.md) | Notch privacy mode from public signals, hiding from capture, private-copy rules and the Touch ID gate | Accepted |
| [0025](0025-claude-usage.md) | Claude Code usage from local logs: opt-in, a user-chosen read-only folder, incremental, estimated cost | Partly superseded by 0032 |
| [0026](0026-public-distribution.md) | Public distribution: a free ad-hoc signed DMG on GitHub Releases, the `io.github.saahasp.eave` bundle ID with a local override, and the login keychain without a team | Accepted |
| [0027](0027-first-run-setup.md) | First-run setup: a guided walkthrough window bound to the real settings, asking for permissions only on a button press, shown automatically only on a fresh install | Accepted |
| [0028](0028-one-click-google-sign-in.md) | One-click Google sign-in: a bundled Desktop client injected at build time and never committed, imported clients first, and one combined read-only consent for Tasks and Calendar | Accepted |
| [0030](0030-guided-tour.md) | Guided tour: coach marks with a spotlight and a morphing arrow over the real notch and menu bar, click-through except the card | Accepted |
| [0031](0031-sign-in-once-to-view-and-edit.md) | Sign in once to view and edit: one consent includes editing, every list is editable by default with a per-list View Only choice, and release builds use only Eave's client | Accepted |
| [0032](0032-agent-usage-codex-and-connect.md) | Agent usage: one-click Connect for Claude Code and Codex, Codex rollout logs without double counting, month and 30-day stats by project and model, and running sessions without hooks | Accepted |

Record significant decisions as they are made, in the same change as their implementation. Use the next unused four-digit number and a short descriptive filename. Include status, date, context, decision, alternatives considered, and consequences. Add the record to this index. When a later decision replaces an earlier one, mark the earlier record as superseded and link both records.
