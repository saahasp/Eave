# 0028 · One-click Google sign-in: a bundled Desktop client injected at build time and one combined consent

Accepted December 26, 2026, for the release after 2.6.0. Builds on [0026](0026-public-distribution.md) for the public DMG and the login keychain, and on the Phase 2 read design and "Replacing Google OAuth configuration" in [architecture.md](../architecture.md). Amends the 2.x rule that every user brings their own OAuth client.

## Context

Connecting Google Tasks and Calendar meant creating a Google Cloud project, enabling two APIs, configuring a consent screen, creating a Desktop OAuth client, downloading its JSON, importing it into Eave and then approving Tasks and Calendar separately. That's about fifteen minutes in a console most people have never seen, and the main reason people who download the DMG don't connect Google at all.

Google's installed-app flow ([OAuth 2.0 for iOS & desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app)) already powers Eave: the system browser, a loopback redirect on `127.0.0.1` with a random port, S256 PKCE and an exact state check ([RFC 8252](https://www.rfc-editor.org/rfc/rfc8252)). For a Desktop client Google says the secret "is obviously not treated as a secret": anything shipped in an app can be extracted, so Google relies on PKCE and the redirect instead. That makes a client shared by every copy of Eave technically sound, as long as it's never treated as confidential.

The maintainer hasn't created that shared client yet, and AGENTS.md requires asking before adding credential or configuration requirements. So the code has to support a shared client without requiring one, and without a real client ever entering git.

## Decision

### A bundled default client, injected at build time, never committed

- `config/Info.plist` has two keys, `EaveGoogleClientID` = `$(EAVE_GOOGLE_CLIENT_ID)` and `EaveGoogleClientSecret` = `$(EAVE_GOOGLE_CLIENT_SECRET)`.
- `config/Eave.xcconfig` sets both build settings empty, then `#include? "GoogleClient.local.xcconfig"`, the same optional-include pattern as `Signing.local.xcconfig`. The local file is ignored by git (`*.local.xcconfig`); the tracked `config/GoogleClient.local.xcconfig.example` has `YOUR_…` placeholders only.
- `scripts/release.sh` passes `EAVE_GOOGLE_CLIENT_ID` and `EAVE_GOOGLE_CLIENT_SECRET` from the environment on the `xcodebuild` command line when they're set (command-line settings win over the xcconfig). `.github/workflows/release.yml` fills them from repository secrets of the same names. Without them the release falls back to the local file if present, else builds with empty values and the import flow. `EAVE_REQUIRE_GOOGLE_CLIENT=1` makes a missing client fatal. The script validates the pair with `scripts/google-client.sh` and checks the built Info.plist, without printing either value.
- `scripts/build.sh` (SwiftPM) copies Info.plist itself, so it fills both keys from the same environment variables or local file through `scripts/google-client.sh`, or removes the keys.
- Validation, in the scripts and at runtime (`GoogleCredentials.DesktopClient.validated(id:secret:)`): both or neither; the ID ends in `.apps.googleusercontent.com` with a non-empty prefix; both contain only `A–Z a–z 0–9 . _ -`; neither is a `YOUR_` placeholder or an unexpanded `$(…)`; at most 256 characters. A half-configured or malformed client reads as absent at runtime (`GoogleBundledClient.Status.invalid`), so a bad build degrades to the import flow rather than failing sign-in.
- `scripts/check-public.sh` already fails on real-looking client IDs (`<digits>-<id>.apps.googleusercontent.com`) and `GOCSPX-` secrets in tracked files. It now also fails on any tracked `EAVE_GOOGLE_CLIENT_ID` or `EAVE_GOOGLE_CLIENT_SECRET` assignment with a literal value, which catches a secret without the `GOCSPX-` prefix in a copied xcconfig.

### Client precedence

New consents use, in order: the client the person imported in Settings (stored in Keychain, as before), then the bundled client, then nothing, which shows the import flow (`GoogleClientChoice.resolve(imported:bundled:)`). Importing stays available under **Settings → Accounts → Google → Advanced** as "Use Your Own OAuth Client…", and "Use Eave's Google Sign-In Again" forgets the imported client. Existing grants keep the client they were made with (unchanged from 2.x), so switching never breaks a working connection. Additional Calendar accounts follow the same order with their own namespaced import.

### One consent for Tasks and Calendar

- `GoogleConnections.connectAll()` requests the union of the two sources' existing read scopes in one browser consent: `tasks.readonly`, `calendar.calendarlist.readonly` and `calendar.events.readonly`. No scope is added and none is broadened.
- Google's granular consent lets the person untick scopes. `OAuthAuthorization.exchangeGranted` accepts any non-empty subset of the requested scopes, never a scope that wasn't requested, and requires a refresh token. A source connects only if all of its read scopes were granted. The result reports the other source as missing, and its existing connection, if any, is untouched.
- Before saving anything, the refresh token is refreshed once against exactly the granted scopes, and each granted source is pulled once. Only then does Eave save one Keychain grant per source. The grants share the client and refresh token, each gets a new connection UUID (a new consent always rebinds the cache, as before), and each records the granted scopes in a new optional `Grant.scopes` field.
- Refresh checks the scopes Google returns against `Grant.scopes` when set, else against the source's own scopes. That's the only change to existing behavior, and it's why the field exists: the strict per-source check would otherwise treat a combined token as unexpected.
- If Google rotates the refresh token while refreshing one source, every grant that held the old token is updated (`GoogleCredentials.rotateRefreshToken(from:to:)`).
- Per-source Connect, Reconnect and Disconnect keep working. Disconnecting one source deletes only that source's grant and cache; the other keeps its copy of the token.

### Migration

None is needed. Grants saved by 2.6 and earlier decode with `scopes == nil` and refresh exactly as before. The Keychain service and account names are unchanged. The write grant, the outbox and pending edits aren't touched by one-click sign-in, so queued changes survive. A downgrade to 2.6 after a combined sign-in sees the combined token's scopes as unexpected and asks to reconnect, which is safe.

### State and messages

`GoogleConnections.signIn` is a `GoogleSignInState`: `idle`, `waitingForBrowser`, `finishing`, `connected(sources:missing:)` or `failed(GoogleSignInFailure)`. Failures map to fixed, friendly categories with no user data: cancelled, declined (`access_denied`), blocked (other OAuth error codes, such as `admin_policy_enforced` or `org_internal`, sanitized to lowercase letters and underscores), timed out, client rejected (HTTP 400 or 401 from the token endpoint), nothing granted, browser unavailable, Keychain unavailable, offline and other. Google shows "Access blocked" pages (an unverified app over its user cap, or an account not on the test list) without redirecting, so they reach Eave as a timeout. The one-click timeout is five minutes rather than two, because an unverified app shows Google's warning first, and its message names that case and points to Advanced.

## Security analysis

- **The secret isn't a secret.** Anyone can read `EaveGoogleClientSecret` from the app bundle. Google documents this for installed apps. Possessing it lets someone start a consent flow that says "Eave", but not obtain tokens for anyone who doesn't approve that flow in their own browser.
- **PKCE and the loopback redirect protect the code.** Each attempt has a fresh 256-bit state and verifier from `SecRandomCopyBytes`, an S256 challenge, a listener bound to `127.0.0.1` on a random port, exact host, port, path and single-parameter checks, and a 5-second per-connection read limit. A code stolen from the redirect is useless without the verifier, which never leaves the process.
- **Tokens stay on the Mac.** Refresh tokens are in Keychain (Data Protection keychain for development-signed builds, the login keychain for the ad-hoc public build, per ADR 0026). Access tokens are held in memory only. The bundled client is in Info.plist, not Keychain, because it's public metadata; an imported client is still stored in Keychain.
- **Least privilege.** Read-only scopes, exactly the ones each feature already used. No identity scope for the main account. Writes still need their own explicit consent and per-collection approval.
- **Abuse and impersonation.** Someone could copy the client into another program. The consent screen would still say "Eave" and show the maintainer's verified domain, and Google applies its own abuse detection to the project. If the client is abused, the maintainer can add a new secret, ship a release with it and disable the old one; copies with the old secret then need an update or their own client.
- **Quota.** Every copy that uses the bundled client shares one Google Cloud project's quotas. The Calendar API's default quota is large; the Tasks API's default daily quota is much smaller and is the first one Eave would reach. Eave already uses incremental Tasks refresh with watermarks, caps cadence (10 minutes frontmost, 30 in the background, longer in Low Power Mode) and backs off on HTTP 429 and `rateLimitExceeded`, honoring `Retry-After`. The maintainer guide covers watching the quota page and requesting an increase, which is free. A person who hits limits can switch to their own client under Advanced.
- **User cap and verification.** Until Google verifies the app, a project using sensitive scopes is limited to 100 users and shows the "Google hasn't verified this app" screen. All of Eave's scopes are sensitive, not restricted, so verification is free and needs no paid security assessment. See [google-oauth-maintainer.md](../google-oauth-maintainer.md).
- **No new network destinations, entitlements or dependencies.** The hosts are the same four Google hosts. The privacy policy at `site/privacy.html` describes exactly what is read and that it stays on the Mac, which Google's verification requires.

## Alternatives considered

- **Commit the client to the repository.** The secret isn't confidential, but committing it would invite forks to reuse the maintainer's quota and verified brand, and the project rule is that credentials stay out of git. Rejected.
- **A hosted token broker or a web client with a server-held secret.** Adds a server, a privacy surface, an availability dependency and possibly cost. Contradicts local-first. Rejected.
- **Google Sign-In SDK or AppAuth.** A new third-party dependency for a flow Eave already implements and tests. Rejected for now; architecture.md still allows a trial if maintenance justifies it.
- **One grant record shared by both sources.** Would change the Keychain layout and the per-source disconnect semantics, and need a real migration. Two grants that share a token keep every existing code path. Chosen instead.
- **Add `openid` and `email` so the main account shows who's signed in.** Non-sensitive, but not needed by any read feature. Left out for least privilege.
- **Keep two consents, one per source.** Simpler, but two browser trips for one decision. Rejected; per-source connect remains for advanced use.

## Consequences

- Release DMGs built with the secrets show one **Continue with Google** button. Builds without them, including most source builds, keep the import flow with a friendlier explanation.
- The maintainer owns a Google Cloud project, its consent screen, verification, quota and secret rotation, documented in `docs/google-oauth-maintainer.md`. Deleting or disabling that client disconnects everyone who used it on their next refresh; they'd reconnect after an update or import their own client.
- Grants can now carry their scopes. Code that builds an `OAuthAuthorization` for a refresh must use `Grant.scopes(defaultingTo:)`.
- `GoogleConnections.hasClient` now means "a client is available" (imported or bundled). `hasImportedClient` and `clientOrigin` tell them apart.
- Manual checks remain: a real consent with the bundled client, the unverified-app screen, a granular partial grant, and Keychain prompts after an update of the public build.
