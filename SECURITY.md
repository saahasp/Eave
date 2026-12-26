# Security policy

Eave handles OAuth tokens, calendar and task data, and clipboard contents, so security reports are taken seriously.

## Supported versions

Only the latest release on the [releases page](https://github.com/saahasp/Eave/releases/latest) receives security fixes.

## Reporting a vulnerability

Please don't open a public issue. Report it privately through [GitHub's security advisories](https://github.com/saahasp/Eave/security/advisories/new) for this repository. Include:

- the Eave version and macOS version
- what an attacker can do, and the steps to reproduce it
- any proof of concept, using synthetic data only

You should get a reply within a week. Once a fix is released, the advisory is published with credit to you unless you'd rather stay anonymous.

## Scope

In scope: token and credential handling (Keychain, OAuth with PKCE and the loopback callback), the `eave://` URL scheme and the agent activity API, clipboard and shelf storage, privacy mode, the sandbox and entitlements, and anything that sends data off the Mac.

Out of scope: the release being unnotarized (that is a known distribution choice), issues that require an already-compromised account or Mac, and problems in Google, Canvas, Open-Meteo or Spotify services themselves.

Never include real tokens, client secrets, calendar data or other personal records in a report.
