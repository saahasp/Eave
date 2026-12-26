# Claude instructions for Eave

The shared project rules live in AGENTS.md (also used by Codex). Follow them:

@AGENTS.md

## Orientation

- Native macOS 26+ app (Swift 6.2 minimum), SwiftUI with focused AppKit bridges. Current release: 2.9.1 (Smooth Start).
- SwiftPM targets: `EaveDomain` (pure logic), `EavePersistence` (SQLite via `CSQLite`), `EavePlatform` (Keychain, OAuth, notifications), `EaveSync` (Google HTTP clients), `Eave` (app and views), and `CZstd` (vendored Zstandard decoder, linked by `EaveDomain`). Tests are in `Tests/EavePhaseZeroTests` (Swift Testing).
- Read `README.md`, then the relevant file in `docs/` (architecture, ADRs, roadmap, the latest milestone note) before changing behavior.

## Commands (run on a Mac, from the repository root)

- Tests: `./scripts/test.sh`
- Targeted tests: `./scripts/swift-local.sh test --filter <Suite>` (`test.sh` takes no arguments)
- Standalone ad-hoc build: `./scripts/build.sh`
- Signed Release build: `./scripts/build-development.sh Release`
- Install a signed build: `./scripts/install-development.sh --from-built "$PWD/.build/xcode/Build/Products/Release/Eave.app"`. It installs to `~/Applications` by default; pass `--destination <path>` for another location, and quit Eave first. Install only when asked.
- Public-safety scan: `./scripts/check-public.sh`

## Working with Claude

- Claude Code runs directly on the Mac with full Xcode, so it can run the scripts above itself. Watch for new strict-concurrency diagnostics on newer toolchains.
- Run targeted tests during development and the full suite before reporting work as verified. Build the signed Release when UI, platform, or entitlement code changes.
- Claude can't physically press keys, observe Notification Center history, or judge VoiceOver speech. Report those as manual checks for a person instead of claiming them.
- AGENTS.md describes reasoning levels for subagents. With Claude, use a larger model or higher effort for architecture, security, and sync work, and a faster model for routine edits, tests, and docs.
- Never stage or commit `config/Signing.local.xcconfig`, OAuth client JSON, `.env` files, SQLite stores, `.build/`, or anything else covered by `.gitignore`. Use path-scoped `git add`, and follow `docs/git-workflow.md` for releases.
