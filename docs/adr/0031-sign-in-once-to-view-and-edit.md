# 0031 · Sign in once to view and edit: one consent covers editing, and edits are on by default

Accepted December 26, 2026, for Eave 2.8. Amends [0028](0028-one-click-google-sign-in.md) (client precedence and the read-only combined consent) and the Phase 3 write gate in [architecture.md](../architecture.md). The maintainer chose this behavior.

## Context

In 2.7.1, **Continue with Google** connected Tasks and Calendar read-only. Editing (checking off, adding and changing tasks and events) needed a second consent under Settings → Collections, and then either disposable **Eave Test** collections or approving each list and calendar one at a time. In the public release nobody found that path, so Eave looked like it couldn't edit Google at all. Settings → Accounts also kept an option to import your own OAuth client, which only matters to people building Eave without the bundled client.

## Decision

### One consent

- `GoogleCombinedConsent.scopes` is the read scopes (`tasks.readonly`, `calendar.calendarlist.readonly`, `calendar.events.readonly`) followed by the existing edit scopes (`openid`, `userinfo.email`, `tasks`, `calendar.events.owned`). No new scope is introduced. All of them were already on the consent screen for the optional edits, and none is restricted.
- Granular consent still lets the person untick scopes. A source connects when its read scopes were granted; full `tasks` also counts for Tasks. Editing turns on only when every edit scope was granted (`GoogleCombinedConsent.editsGranted`). Otherwise Eave connects view-only and Settings offers **Turn On Editing**, which runs the same sign-in again.
- After the read grants are saved, `GoogleWrites.adopt` verifies the account through OpenID Connect (verified email, non-empty subject), saves the edit grant with the same client and refresh token, and records the granted scopes in the new optional `WriteGrant.scopes`. Edit refreshes validate against those scopes; a grant without them (the separate edit consent) still expects exactly the edit scopes. A rotated refresh token updates the read grants and the edit grant together.
- If the account differs from an earlier edit grant, the new grant replaces it. Queued changes for the old account stay saved and blocked, as after disconnecting.

### Edits on by default, per-list choice

- With a one-click edit grant (`editsByDefault`), every eligible collection that is shown is approved through the existing personal approvals: every task list, and calendars the account owns (`minAccessRole=owner`). Approvals keep their per-approval UUID, so queue pinning, conditional updates with ETags and conflict handling are unchanged.
- Eligible collections are loaded at launch, on activation when they aren't loaded yet, and after sign-in, so a list created in Google later becomes editable without another step.
- **Settings → Lists** (renamed from Collections) has one choice per list or calendar: **View and Edit**, **View Only** or **Hidden**. View Only is remembered in `CollectionAccess.viewOnlyCollections` (optional, so older stores decode) and default approval never overrides it. Hidden keeps the edit choice for when the list comes back. Calendars Eave can't edit offer only View Only and Hidden.
- Recurring events, attendee changes and other limits from Phase 3 still apply. Additional Calendar accounts stay view-only. Canvas and Apple Reminders are unchanged.

### Eave's own client only, in release builds

- `GoogleClientChoice.resolve` now prefers the bundled client over an imported one. A build with a bundled client hides the import options in Settings and setup, and new sign-ins always say "Eave". An imported client still serves builds without a bundled client, such as most source builds, which keep the import flow and the Advanced section.
- Existing grants keep the client they were made with until the next sign-in, as before.
- The developer-only test-write section (separate consent, **Eave Test** collections) is shown only in builds without a bundled client, or when an older separate edit grant exists.

## Security and privacy

- The scopes are the ones 2.7.1 already requested for optional edits, so the consent screen configuration and the verification scope list don't change. The consent screen now shows edit access at the first sign-in, which is what people expect from an app that checks off tasks.
- `calendar.events.owned` can't change calendars the person doesn't own, and Eave adds its own checks before every write (concrete IDs, current destination metadata, ETags for personal edits).
- The account's email and subject come from OpenID Connect and are stored in the Keychain edit grant only, to keep edits bound to the same account. The privacy policy says so.

## Consequences

- People who signed in with 2.7.1 see **Turn On Editing** and sign in once more.
- Editing in the published app no longer needs any setup. Making a list view-only is one menu in Settings → Lists.
- Manual checks remain: a real consent with all seven scopes, unticking edit scopes on Google's screen, checking off a task and editing an owned event, and the Keychain prompts after an update.
