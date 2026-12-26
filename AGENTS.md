# Working on Eave

Eave is a native macOS productivity app built around the MacBook notch. These rules apply to every contributor, human or AI agent (Codex, Claude Code and others). Start with [README.md](README.md), then read the relevant design notes in [docs](README.md#documentation). [CONTRIBUTING.md](CONTRIBUTING.md) covers the pull request workflow.

## Before you change behavior

- Read the architecture document, the relevant ADRs and the latest milestone note before changing how something works.
- Ask the maintainer before adding requirements for credentials, external configuration or additional permissions or entitlements.
- Discuss paid services, new third-party dependencies and new network destinations in an issue first.

## Engineering constraints

- Use Swift and SwiftUI. Use focused AppKit bridges for macOS windowing and system integration.
- Google Tasks and Google Calendar own their respective records. Keep provider identities, capabilities, and sync state explicit. Preserve pending edits across restarts and surface conflicts.
- Keep credentials in Keychain. Keep real account data, tokens, and personal records out of logs, fixtures, screenshots, and git. Use synthetic fixtures (`example.com`, `example.edu`, made-up courses and names) and dedicated test lists/calendars for write tests.
- Keep UI work on the main actor, isolate provider and storage work, and inject clocks, HTTP clients, and stores at test boundaries.
- Prefer native APIs, event-driven work, and measured performance. Use public APIs for all system surfaces. Preserve a usable dashboard and menu bar when optional permissions or integrations are unavailable.
- Record changes to ownership, sync semantics, permissions, distribution, or dependencies in the architecture documents before implementing them.
- Run `./scripts/check-public.sh` before opening a pull request. It fails on personal data, local paths and credentials in tracked files.

## Multi-agent development

- The primary agent owns architecture, scope, task coordination, review, and integration.
- Delegate when parallel work materially improves speed or quality. Start with at most three concurrent subagents and prefer read-only investigations.
- Assign specialists as needed for macOS, security, persistence, UI and UX, integrations, and testing. Use higher reasoning for architecture, security, and complex integrations, and lighter settings for routine implementation, testing, and documentation where supported.
- Give concurrent editors isolated worktrees or non-overlapping file ownership. Keep task briefs scoped and avoid duplicate work.
- Independently review contributions and verify integrated behavior before reporting it. Keep orchestration out of the application.
