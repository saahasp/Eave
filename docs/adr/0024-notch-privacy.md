# 0024 · Notch privacy and security

Accepted December 25, 2026, for Eave 2.6 · Notch Platform. Builds on [0017](0017-notch-platform.md) and [0018](0018-clipboard-history.md). Recorded before implementation, as AGENTS.md requires for a new system surface.

## Context

The open notch shows the most personal things Eave holds: clipboard history, quick notes, task and calendar titles and what's playing. The usual way that leaks is a shared or mirrored screen. A Zoom share, a Google Meet presentation or a projector shows whatever the pointer happens to open. A Mac left unlocked on a desk is the second way. Veylit (MIT) solves both with an automatic privacy mode and a Touch ID gate. Its screen-sharing detection relies on the private SkyLight call `SLSIsScreenWatcherPresent`, which Eave doesn't use. Atoll (GPL) has a similar mode and is not copied.

Three things are added:

1. **Privacy mode**, automatic and manual, which hides content while it's on.
2. **Hiding the notch windows from screenshots and screen recordings.**
3. **A Touch ID gate** in front of the Clipboard and Notes modules.

None of them needs a new entitlement, Info.plist key or permission prompt.

## Decision

### What turns privacy mode on

Only public APIs, and nothing that needs Screen Recording, Accessibility or any other permission:

- **Display mirroring.** `CGGetOnlineDisplayList` and `CGDisplayIsInMirrorSet` (CoreGraphics) report whether any online display is in a mirror set, with at least two displays online. That covers a mirrored projector or TV, AirPlay mirroring and Sidecar in mirror mode. It's checked at start, on `NSApplication.didChangeScreenParametersNotification` and on wake.
- **A meeting app sharing the screen.** Some meeting apps start a separate helper app only while they share: Zoom's `us.zoom.CptHost` and `us.zoom.caphost`, Webex's `com.cisco.webexmeetingsapp.sharing` and the new Teams' `com.microsoft.teams2.sharing` (the list Veylit uses). `NSWorkspace.runningApplications` is read once at start. After that `NSWorkspace.didLaunchApplicationNotification` and `didTerminateApplicationNotification` keep it current, and only events for those bundle IDs trigger a check. The Zoom IDs are known to behave this way. The Webex and Teams IDs come from Veylit and haven't been confirmed on this Mac.

Detection is event-driven. There is no timer and no polling.

What isn't detected, and why:

- **Sharing from a browser** (Google Meet, Teams on the web) and FaceTime or Slack screen sharing. The only public tells are window titles such as "… is sharing your screen", and `CGWindowListCopyWindowInfo` returns other apps' window names only with Screen Recording permission. Window owner names and layers alone don't distinguish the browser's share bar from any other window. The manual toggle covers these.
- **Someone viewing this Mac through Screen Sharing or Apple Remote Desktop**, and recordings with QuickTime or the screenshot toolbar. These run as system daemons or agents without a public "being captured" signal. The private `SLSIsScreenWatcherPresent` would catch them, and it isn't used. Hiding from capture (below) covers recordings.
- **The camera.** A camera in use means a call, not a shared screen, so it isn't a trigger. Eave's own Camera mirror therefore can't trigger privacy mode either.

Extended (non-mirrored) displays, including AirPlay and Sidecar used as a separate display, don't count. They show their own content, not the screen with the notch.

### Manual control and auto-off

- **Privacy mode** is offered in the notch's right-click menu ("Turn On Privacy Mode for 1 Hour" or "Turn Off Privacy Mode") and in Settings → Notch → Privacy. There's no global shortcut.
- Turning it on by hand keeps it on for one hour, then it turns itself off. Turning it on again restarts the hour.
- Turning it off while a share or mirror is detected dismisses that detection until it ends. It doesn't come straight back on, and it turns on again automatically for the next share or mirror.
- **Turn on automatically while the screen is shared or mirrored** (`notch.privacy.automatic`) is on by default. With it off only the manual control applies.
- The state rules are pure and tested (`NotchPrivacyState` in `EaveDomain/PrivacyRules.swift`). The app sets `NotchPresentation.privacyActive` from them.

### What privacy mode hides

The decision is made centrally in `NotchContent`'s module dispatch, with one wrapper, so module files don't each implement it:

- **Clipboard and Notes** show a placeholder instead of their content: "Clipboard hidden" or "Notes hidden", the reason (or when the manual hour ends) and a **Turn Off Privacy Mode** button.
- **Music, Calendar and Tasks** keep their layout, with text and images redacted (SwiftUI's `.redacted(reason: .placeholder)`) and hidden from VoiceOver. Redaction can't spare individual controls without editing the module files, so control glyphs turn into gray shapes too. They stay where they were and still work. The Now Playing row under other modules is redacted the same way.
- While privacy mode is on, the open panel's header shows an accent crossed-out eye before the pin. Its tooltip gives the reason, and clicking it turns privacy mode off.
- **Focus, Countdowns, Shelf, Camera, System and Agents** are unchanged. The timer is useful in a meeting and carries no personal text beyond the linked task, which Focus shows only while a session runs.
- The closed tab reads `privacyActive` and hides titles in its own stream (NotchCompactTab.swift).
- **Clipboard history pauses capture.** While privacy mode is on, the change check skips each change without reading it, so nothing copied during a share is kept. Capture resumes with the next copy after privacy mode turns off.

### Private-looking copies are never kept

Independent of privacy mode, clipboard history now also skips text that looks like a secret, before it's stored (`PrivateContent.looksPrivate`, adapted from Veylit's `LinkPreview.looksPrivate`):

- A link (the whole copy is one http or https URL) with a user name or password in it, or whose host, path, query or fragment contains a word such as token, auth, oauth, secret, password, reset, verify, magic, invite, login, session, otp, signature or credential, or whose path step or query name is code, key, access, ticket, id_token and similar. Meeting links (meet, zoom) count, since they let anyone join.
- A long run of letters and digits in a link's query values or fragment, which is usually a one-time code. Veylit also checks path steps. Eave doesn't, because document links (Google Docs, GitHub commits) carry long IDs in the path and are exactly what people copy.
- Veylit's local-host and port rules are dropped. They exist to avoid fetching a local page, and a `localhost:3000` link isn't secret.
- A single token that matches a well-known credential format: GitHub (`ghp_`, `gho_`, `ghs_`, `ghu_`, `github_pat_`), Slack (`xox…-`), OpenAI and Anthropic (`sk-`), Stripe (`sk_live_`, `rk_live_`), AWS access key IDs (`AKIA` and `ASIA` with 16 more characters), Google API keys (`AIza`), a JSON Web Token (three base64url parts starting `eyJ`), or a PEM private key block.

### Hiding the notch from screenshots and recordings

Both notch panels set `NSWindow.sharingType = .none` while **Hide the notch from screenshots and screen recordings** (`notch.privacy.hideFromCapture`) is on, and `.readOnly` (AppKit's default) while it's off.

It's **on by default**. The notch is an overlay of personal data, and it's almost never meant to be in a screenshot or a shared screen. It costs nothing at run time. What it costs is that the person can't screenshot the notch themselves. The render gallery (`scripts/render-gallery.sh`) draws the surfaces without screen capture, and the setting can be turned off.

It was verified on this Mac (macOS 27.3.1) with two test windows, one `.none` and one `.readOnly`. `screencapture` and ScreenCaptureKit's `SCScreenshotManager` with a display filter both left out the `.none` window and kept the other. A single-window `SCContentFilter(desktopIndependentWindow:)` capture of the `.none` window came back transparent. `SCShareableContent` still lists the window. During macOS 15 there were reports that ScreenCaptureKit ignored `sharingType`. That isn't the case on this release, but Apple doesn't document `sharingType` as a security boundary, so privacy mode doesn't depend on it. A display mirror always shows the notch, since mirroring isn't capture.

### Touch ID gate

- **Require Touch ID for Clipboard and Notes** (`notch.privacy.requireUnlock`) is **off by default**.
- While it's on, opening either module shows a locked placeholder with an **Unlock** button. The button asks `LAContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason:)`. That's Touch ID or an Apple Watch where available and the Mac's password otherwise. macOS does the asking and Eave only receives yes or no. Eave never prompts on its own, for example when hover lands on one of these modules.
- One unlock covers both modules. They stay unlocked while one of them is on screen and for 5 minutes after it was last shown. They lock again at once when the screen locks (the `com.apple.screenIsLocked` distributed notification, which is undocumented but long-standing and public to observe), the screens sleep, the Mac sleeps or the session is switched away. If the lock notification ever stops being posted, the screens-sleep signal and the 5-minute limit still apply.
- Turning the gate off asks for authentication first. Otherwise anyone at the Mac could turn it off. Turning it on needs no authentication.
- The notch is pinned open while the system dialog shows, so the click into the dialog doesn't dismiss it.
- The gate keeps people at an unlocked Mac out of the two modules. It doesn't encrypt the files behind them. That's FileVault's job, and clipboard history is already excluded from backups (ADR 0018).
- The grace rules are pure and tested (`NotchUnlockGrace` in `EaveDomain/PrivacyRules.swift`).

### Entitlements and permissions

- LocalAuthentication needs no entitlement in the App Sandbox and no Info.plist key on macOS. `NSFaceIDUsageDescription` is iOS-only.
- CoreGraphics display queries, `NSWorkspace` running applications and notifications, `DistributedNotificationCenter` observation and `NSWindow.sharingType` need none either.
- Nothing is added to either entitlements file.

### Provenance

`PrivateContent.looksPrivate`, the share-helper list, the mirroring check and the unlock flow are adapted from Veylit (MIT), Copyright (c) 2026 Veylit contributors, and marked so in the source. Nothing comes from Atoll.

## Alternatives considered

- **`SLSIsScreenWatcherPresent` (SkyLight).** It's the only reliable "someone is capturing the screen" signal, and it's private API. Rejected.
- **Reading window titles with `CGWindowListCopyWindowInfo`.** It would catch browser shares, but it needs Screen Recording permission, and that's a far bigger grant than this feature is worth.
- **Polling every 2 seconds, as Veylit does.** It's only needed for the SkyLight and camera checks. Both signals Eave uses post notifications.
- **The camera as a trigger.** A call isn't a share, and it would also need Eave's own Camera mirror excluded.
- **Hiding everything in privacy mode.** Blanking Focus and the timer during a meeting makes the notch useless when it's most handy. Redacting titles but keeping controls is the middle ground.
- **Prompting for Touch ID automatically when a gated module opens.** Hover and peeks can land on these modules without intent, and a surprise system dialog is worse than one click.
- **Separate gates for Clipboard and Notes.** That's one more setting for no clear gain. One gate covers both.
- **Hiding from capture off by default.** Cheaper for screenshots, but leaving private data in every recording by default is the wrong trade for a personal notch.

## Consequences

- No new permissions, entitlements or timers. Detection costs one display-list query per screen change and a bundle-ID comparison per app launch or quit.
- Browser-based screen shares aren't detected. The person turns privacy mode on from the right-click menu for those.
- With hiding from capture on, screenshots and recordings show the screen without the notch. That includes the person's own screenshots, until they turn the setting off.
- Some links are no longer saved to clipboard history: sign-in, reset, invite and meeting links, links that carry tokens, and pasted API keys.
- Manual checks a person must do, since an agent can't: start a Zoom share and a Google Meet share, mirror to a display, use Touch ID and the password fallback, and lock the screen while unlocked.
