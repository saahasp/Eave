# 0026 · Public distribution as a free, ad-hoc signed DMG

Accepted December 25, 2026, for Eave 2.6. Changes distribution, signing and the bundle identifier. Amends the Keychain storage described in [Phase 0](../phase-0.md#data-protection-keychain-and-signing) and [0008](0008-canvas-calendar-feed.md) for builds without a team.

## Context

Until now Eave was built only for its maintainer, with a free Personal Team (Apple Development certificate, Xcode-managed provisioning profile) and a personal reverse-DNS bundle identifier. Anyone should now be able to download it for free from GitHub Releases. Eave must not introduce a paid service (AGENTS.md), so there is no Developer ID certificate and no notarization. A Personal Team's Apple Development signature only runs on the signer's registered Mac, so it is not a distribution signature either.

Facts that shaped the decision, checked on this Mac with Xcode 27.3 on macOS 27.3:

- An ad-hoc signed, sandboxed build of Eave gets `OSStatus -34018` (`errSecMissingEntitlement`) when it adds an item to the Data Protection keychain. Lookups return "not found" rather than failing, so the problem only shows on save. The Phase 0 log recorded the same result. The Data Protection keychain needs an application identifier, and only a provisioning profile grants one.
- The same build passes write, read, update, delete and absence checks (`--verify-keychain`) against the login keychain, inside the App Sandbox.
- The `keychain-access-groups` entitlement in `config/EaveDevelopment.entitlements` can't be honored without a profile. `config/Eave.entitlements` is identical except for that key.
- Every other entitlement Eave uses (App Sandbox, camera, Apple Events with scripting targets for Music and Spotify, calendars, location, user-selected read-only files, network client and server) is a plain sandbox or hardened runtime entitlement that an ad-hoc signature carries.

## Decision

### Package and channel

- Each release is a compressed (UDZO) disk image, `Eave-<version>.dmg`, with a `Eave-<version>.dmg.sha256` beside it, attached to a GitHub Release for the tag `v<version>`. The image holds `Eave.app` and a link to `/Applications` over a dark background that says to drag one onto the other.
- `scripts/release.sh` builds it from a clean derived-data folder. `.github/workflows/release.yml` runs the same script on a pushed `v*` tag and uploads both files with the workflow's own `GITHUB_TOKEN`. No secrets, certificates or paid accounts are involved. The steps are in [releasing.md](../releasing.md).
- The release version is `CFBundleShortVersionString` in `config/Info.plist`. The script refuses a version argument or tag that doesn't match it.

### Signing

- Release builds are signed ad-hoc (`CODE_SIGN_IDENTITY=-`, no team, no provisioning profile), with the hardened runtime on and `config/Eave.entitlements`. The script verifies the result with `codesign --verify --deep --strict` and checks that no team identifier or `get-task-allow` slipped in.
- The binary is universal (arm64 and x86_64). macOS 26 still runs on some Intel Macs, which have no notch, so they get the menu bar and dashboard.
- No notarization. Gatekeeper blocks the first launch of a quarantined app it can't verify. Since macOS 15, Control-click → Open no longer bypasses that, so the first launch takes these steps:
  1. Open the disk image and drag Eave to Applications.
  2. Open Eave from Applications. macOS says it can't verify the app. Click **Done**.
  3. Open **System Settings → Privacy & Security**, scroll to Security, and click **Open Anyway** beside the Eave message. Confirm with Touch ID or the login password, then click **Open Anyway** in the dialog.
  4. Later launches open normally. Each new version needs steps 2 and 3 once.
  The terminal alternative, `xattr -dr com.apple.quarantine /Applications/Eave.app`, is documented as an option for people who have checked the SHA-256, not as the main path.

### Bundle identifier

- The public identifier is `io.github.saahasp.eave`, set in the tracked `config/Eave.xcconfig`. It is tied to the GitHub account that publishes the releases, not a domain Eave doesn't own.
- The ignored `config/Signing.local.xcconfig` (included last) may override `PRODUCT_BUNDLE_IDENTIFIER` and holds `DEVELOPMENT_TEAM`. The maintainer's local file sets a different local identifier, so that development build keeps its existing sandbox container, defaults domain, Keychain items, notification permissions and privacy grants. `config/Signing.local.xcconfig.example` shows the format. No team ID is in tracked configuration.
- `scripts/release.sh` always passes the public identifier on the command line, so a public build never picks up a local override.
- Code derives every reverse-DNS name from the running bundle: `AppIdentity.bundleIdentifier` in `EavePlatform` reads `Bundle.main.bundleIdentifier` and falls back to the public identifier outside an app bundle (SwiftPM tests, `swift run`). Logger subsystems, Keychain services (`<id>.google.read.v1`, `<id>.canvas`, the Phase 0 probes) and dispatch queue labels use it. `Info.plist` takes `CFBundleIdentifier` and the URL type name from `$(PRODUCT_BUNDLE_IDENTIFIER)`. `scripts/build.sh` resolves the same value for its SwiftPM bundle.
- Short app-scoped names that never left the app (`eave.focus.*` notification identifiers, `eave.*` activity provider IDs, UserDefaults keys in the standard domain) stay as they are. Notifications and the standard defaults domain are already per bundle.
- Two copies with different identifiers can be installed side by side and keep separate data. Both register the `eave://` scheme, and Launch Services sends a link to one of them, so a developer running both should expect agent hooks to reach whichever copy macOS picks.

### Keychain without a team

- `KeychainStore` checks once per process whether its own signature carries `com.apple.application-identifier`. With it (development builds), items stay in the Data Protection keychain, device-only and unsynchronized, exactly as before. Without it (ad-hoc public builds), items go in the user's login keychain as generic passwords for the same service and account, unsynchronized. The choice never mixes stores within one process.
- Credentials therefore stay in Keychain in every build. Login keychain items are protected by the login password and an access list that trusts the app that created them. They don't carry the device-only accessibility class, and an ad-hoc signature's designated requirement is its code hash, so after each update macOS may ask once whether the new Eave may use its saved Google client, Google grants or Canvas feed. Choosing **Always Allow** keeps the item. Denying it shows the source as disconnected, and reconnecting stores a fresh item.

### Updates

- There is no auto-updater and no update check. People download a new DMG from the Releases page and replace the app in Applications. Data lives in the sandbox container and Keychain, keyed by the bundle identifier, so it survives replacement.

## Alternatives considered

- **Developer ID signing and notarization.** The proper public path, with a normal first launch. Needs the paid Apple Developer Program, which is out of scope without approval. Moving to it later only changes `scripts/release.sh` and the first-launch steps. The bundle identifier and data stay.
- **Personal Team signature for the public build.** Its profile lists only the signer's own Mac, so it would not run elsewhere.
- **Unsigned binaries.** Apple silicon refuses to run unsigned arm64 code, so at least an ad-hoc signature is required.
- **Dropping the sandbox for the public build.** It would avoid nothing (the Keychain limit is about the application identifier, not the sandbox) and would remove a protection.
- **Keeping a different local identifier as the public one.** Ties a public product to a personal reverse-DNS name, and a public build would share the maintainer's container and Keychain service names on his Mac.
- **A file of credentials in the container for ad-hoc builds.** Breaks the rule to keep credentials in Keychain.
- **Sparkle or another updater.** Adds a dependency and a signing key to protect. Not worth it until the app is notarized.

## Consequences

- Anyone on macOS 26 or later can install Eave for free. The first launch of each version needs the Privacy & Security step above.
- Google and Canvas connections work in the public build through the login keychain. Expect one Keychain access prompt per stored item after an update.
- The maintainer's development build is unchanged once the local configuration sets the original identifier. Without that line it would build as `io.github.saahasp.eave` and start with an empty container and Keychain.
- `scripts/install-development.sh` and `scripts/render-gallery.sh` resolve the configured identifier instead of hard-coding it.
- GitHub's hosted macOS images may lag the macOS 26 SDK this project needs. The release workflow selects the newest Xcode on the runner and fails loudly if it is too old; releases can always be built locally with the same script and uploaded with `gh release upload`.
