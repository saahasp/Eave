# Contributing to Eave

Thanks for your interest in Eave. Bug reports, fixes, documentation and well-scoped features are all welcome.

## Before you start

- Read [README.md](README.md), [AGENTS.md](AGENTS.md) (the engineering rules for humans and AI agents alike), and the relevant files in [docs](docs/), especially [architecture](docs/architecture.md) and the [ADRs](docs/adr/README.md).
- For anything larger than a small fix, open an issue first. Changes to provider ownership, sync semantics, permissions, entitlements, distribution or dependencies need an ADR or an architecture update before code.
- Eave has no third-party dependencies and no paid services. Discuss any proposal to add one in an issue first.

## Development setup

You need macOS 26 or later on Apple silicon, full Xcode with the macOS 26 SDK, and Swift 6.2 or later.

```sh
./scripts/test.sh                                # full test suite
./scripts/swift-local.sh test --filter <Suite>   # one suite
./scripts/build.sh                               # ad-hoc signed app
./scripts/build-development.sh Release           # signed with your team, see README
./scripts/render-gallery.sh                      # render surfaces with synthetic data
./scripts/check-public.sh                        # scan tracked files for personal data
```

Put your Apple team ID in `config/Signing.local.xcconfig` (ignored by git), never in the project file.

## Guidelines

- Use Swift and SwiftUI, with focused AppKit bridges only where SwiftUI can't do the job. Keep UI on the main actor and inject clocks, HTTP clients and stores at test boundaries.
- Add or update Swift Testing tests in `Tests/EavePhaseZeroTests` for behavior changes. Keep logic in `EaveDomain` where it can be tested without the app.
- Use synthetic data only: `example.com` and `example.edu` hosts, made-up names, courses and events. Never commit real account data, tokens, OAuth client JSON, SQLite stores, screenshots of personal data, or signing assets.
- Keep the dashboard and menu bar usable when optional permissions or integrations are unavailable.
- Note anything you couldn't verify yourself, such as physical keyboard shortcuts, VoiceOver speech or Notification Center behavior, as manual checks in the pull request.

## Pull requests

1. Fork the repository and create a branch from `main`.
2. Make focused commits with clear messages.
3. Run `./scripts/test.sh` and `./scripts/check-public.sh`, and make sure both pass. To also catch your own name or other personal terms, list them in the ignored file `.public-denylist.local` (the script header explains the format).
4. Open a pull request using the template, describing what changed, why, and how you tested it.

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE). Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
