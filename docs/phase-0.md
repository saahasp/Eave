# Phase 0 verification

Measured November 29, 2026 (Eastern), on an Apple silicon MacBook Pro with macOS 27.2.1.

## Results

| Gate | Evidence | State |
| --- | --- | --- |
| Toolchain and build | Xcode 27.2 (27B52), Swift 6.4.2, SDK 27.2; Xcode first-launch status succeeded. Release package built and signed. `file` reported arm64 and `vtool` confirmed macOS 26.0 minimum and SDK 27.2. | Passed in managed session |
| Automated tests | Five Swift Testing tests passed, including a parameterized OAuth test for both providers. Fixtures covered PKCE, strict callback validation/denial, refresh, scoped GET, rejection of broader scope and failed refresh. | Passed |
| SQLite | The unit test and signed GUI probe committed a transaction and reopened the database in disposable storage. | Passed |
| App launch | The signed arm64 app opened in the logged-in graphical session. The Eave SwiftUI window and diagnostics control were visible. Direct launch from the managed shell failed before app entry. | Passed in graphical session |
| Signed entitlements | Strict ad-hoc signature verified. The signed app was denied read access to a synthetic file outside its container that was readable from the build shell. Sandbox client/server networking passed a real ephemeral IPv4 loopback HTTP callback, including rejection of invalid state, timeout and cancellation. The bundle declares no Reminders, microphone, Accessibility or broad file entitlement. | Signed development entitlements and runtime SQLite and loopback verified. The negative file-read probe passed in the ad-hoc build. |
| Developer signing and Keychain | Xcode confirmed a signed-in free Personal Team and an Apple Development certificate. The native target generated and embedded an Xcode-managed profile. The macOS profile contains the Eave application identifier and authorizes a Keychain group. The latest Xcode reports record successful development signing and the app launched on the Mac. The managed shell returns CSSMERR_TP_NOT_TRUSTED for both Eave and Apple’s Terminal, while the graphical app runs. The original stall is no longer reproducible. The ad-hoc build previously returned OSStatus -34018. | Passed. The signed app created and read a synthetic item, reopened it after termination, and on a clean-rebuilt executable read, updated, reread, deleted and verified absence. |
| Live Google OAuth | User approved setup. This session could not resolve accounts.google.com; a Google Desktop client and isolated test account are still needed. No real provider operations were made. | Pending in Phase 2 |
| Energy and performance | A signed Release app self-sample measured startup at 244.2 ms and a 31.9 s visible idle window at 0.0046% of one core, 92.11 MiB RSS and 27.83 MiB physical footprint. Kernel energy delta was 26,469,144 nJ (26.47 mJ), with 0 package-idle wakeups and 18 interrupt wakeups. | Initial measured shell baseline |
| Git | Original bundle integrity verified. After manual recovery and push, local `main` matched the recovered `origin/main` tracking ref at `9f17f11`. The checkout contains `a9f56b2`, `cfc2062`, `96a13bf`, and `9f17f11`. | Recovered locally. See [Git workflow](git-workflow.md). |

## Reproduce in Terminal

Xcode should be installed and selected. Use a logged-in graphical session for window and Keychain checks.

```sh
./scripts/build.sh
./scripts/test.sh
open .build/app/release/Eave.app --args --phase-zero
./scripts/verify-app.sh
```

The shell also exposes an on-demand **Run Phase 0 verification** button. For the negative sandbox test, create the known readable fixture beforehand from Terminal with `printf '%s\n' synthetic > .build/phase0-sandbox-fixture`. Keep the window visible while it takes the 30-second sample. The probe writes only a synthetic Keychain value and a disposable SQLite file.

The source has no third-party package dependencies. The normal workflow uses SwiftPM’s default build engine and manifest sandbox. In this managed session nested manifest sandbox creation was denied and Swift Build could not execute its dSYM step. The documented local fallback for this dependency-free checkout was `EAVE_SWIFTPM_NO_INNER_SANDBOX=1` on the build and test scripts. It selects the native build engine and disables SwiftPM’s inner manifest sandbox only. The app’s own signed sandbox entitlement remains enabled.

### Data-protection Keychain and signing

Open `Eave.xcodeproj`, choose **EaveDev → My Mac**, and use **Signing & Capabilities → Automatically manage signing → Personal Team**. The shared bundle ID is set in `config/Eave.xcconfig`. The team selection belongs in ignored `config/Signing.local.xcconfig` as `DEVELOPMENT_TEAM = <team ID>`. Xcode's team selector may write the value into the project file. Move it to the local config before staging. If prompted, enter Apple Account credentials and two-factor codes directly in Xcode. Do not enroll in a paid program.

The Xcode target uses App Sandbox plus client/server networking, and the empty `keychain-access-groups` capability declaration caused Xcode to generate an embedded profile with the app-specific signed identifier. The implementation uses the default per-app Keychain group, without granting another application group. Development builds may also carry Xcode's debugger entitlement. The standalone ad-hoc build keeps the original sandbox and network entitlements. [Apple profile requirements](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) · [macOS Keychain models](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)

If the system asks to unlock the login Keychain or grant `codesign` use of the Apple Development private key, review and approve that prompt locally. If a prior signing operation was interrupted and Xcode reports a `.cstemp` subcomponent, use **Product → Clean Build Folder**, then retry. From an unrestricted Terminal:

```sh
./scripts/build-development.sh
bundle="$PWD/.build/xcode/Build/Products/Debug/Eave.app"
codesign -d --entitlements - "$bundle"
./scripts/verify-app.sh "$bundle"
```

Verify the embedded profile, stable app identifier and sandbox in the signed bundle. The verification script runs write, read, update, read-updated, delete and absence in separate processes. For cross-rebuild verification:

```sh
app="$bundle/Contents/MacOS/Eave"
probe=$(uuidgen)
"$app" --verify-keychain write "$probe"
./scripts/build-development.sh
"$app" --verify-keychain read "$probe"
"$app" --verify-keychain update "$probe"
"$app" --verify-keychain read-updated "$probe"
"$app" --verify-keychain delete "$probe"
"$app" --verify-keychain absent "$probe"
```

Xcode runs the same app from its own DerivedData when launched in the IDE. The GUI **Run Phase 0 verification** button can write a synthetic value in one process and test read, update and delete after quitting and opening a rebuilt app. Keep the team and bundle identifier stable. Apple documents short-lived Personal Team provisioning. Renewal should preserve the app identifier and access group. Validate this before relying on saved credentials across profile expiration. [Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account)

If provisioning ultimately proves unsuitable, investigate the macOS file-based login Keychain with a stable code signature and item ACL. It stores secrets in Keychain but uses different access controls, may prompt when identity changes, and lacks the current Data Protection Keychain's device-only access semantics. Test that design in the sandbox before proposing a switch. The current Keychain architecture remains in place.

### Original Phase 0 Google probes

Use the [Phase 2 instructions](phase-2.md) to verify Google connections in Today. The commands below reproduce the earlier connectivity probes with their original scopes.

1. In a dedicated Google account, create a dummy Tasks list and one dummy event in that account’s primary calendar. Use a browser profile signed into the test account.
2. In [Google Cloud Console](https://console.cloud.google.com/), create or select a dedicated test project. In **APIs & Services → Library**, enable **Google Tasks API** and **Google Calendar API** individually.
3. In **Google Auth Platform**, configure **Branding** with an app name and contact details. In **Audience**, choose **External**, leave publishing status in **Testing**, and add only the test account under **Test users**.
4. In **Data Access**, add `https://www.googleapis.com/auth/tasks.readonly` and `https://www.googleapis.com/auth/calendar.events.owned.readonly`. Calendar uses the owned-events scope because the test account owns the calendar being read.
5. In **Clients → Create client**, choose **Desktop app**. Download its JSON to a user-only readable location outside the checkout. Eave uses the desktop loopback redirect with PKCE and an ephemeral port. It requests exactly one scope per provider probe. [Google OAuth client setup](https://developers.google.com/workspace/guides/create-credentials) · [Calendar Events list scopes](https://developers.google.com/workspace/calendar/api/v3/reference/events/list)

```sh
app=.build/xcode/Build/Products/Debug/Eave.app/Contents/MacOS/Eave
client=/absolute/path/to/desktop-client.json
"$app" --verify-google authorize tasks < "$client"
"$app" --verify-google refresh tasks < "$client"
"$app" --verify-google authorize calendar < "$client"
"$app" --verify-google refresh calendar < "$client"
"$app" --verify-google clear tasks < "$client"
"$app" --verify-google clear calendar < "$client"
```

First test a consent denial, then authorize and refresh in independent processes. Each successful authorization or refresh makes one read-only GET requesting at most one item ID and discards the response body. Clear removes locally saved test tokens. Revoke the test grant in the Google account after the run. Testing-mode refresh tokens can expire in seven days. The prototype does not pursue consent verification or production distribution.

### Performance measurement

The initial sample used the graphical session, the empty Release window visible, and AC Power reported by pmset. The app computed startup from Darwin process creation to its first visible-window observation. It sampled process counters twice around one 30-second asynchronous wait, with no periodic sampling, before any functional probes. This is one process launch and one idle window. A follow-up ad-hoc Release smoke test measured 348.2 ms launch, 0.0019% idle CPU, 91.83 MiB RSS, 27.55 MiB footprint and 14.27 mJ OS-attributed energy over 30.5 s, with 0 package-idle wakeups and 19 interrupts. These short samples are smoke measurements. Use the longer workflow below for p95, ten-minute idle and repeatability.

Connect power or record battery state and Low Power Mode. Close profilers and heavy background apps. Leave the empty Release window visible with the Mac awake and the display unchanged. Run:

```sh
python3 scripts/measure.py --launches 20 --idle-seconds 600
```

The script restarts the process 20 times and measures through its visible-window marker using a monotonic clock. It reports median and nearest-rank p95. This is a process-cold, potentially filesystem-warm measurement and the marker is a visibility proxy, so it does not include verified first paint or input latency. A separate app instance settles for five seconds, then the script samples Darwin process counters around ten minutes of idle time. CPU is a fraction of one logical core. It reports resident and physical-footprint memory separately, plus increments in package-idle and interrupt wakeups and the OS-attributed energy counter. This counter is not whole-system wall power and a zero delta alone does not establish zero energy use. Repeat on battery, then validate energy with Instruments where available. Record OS, power source, visibility, sample duration and Release settings alongside results. Phase 1 must establish its own feature baseline.

## Next phase

See [Phase 1](phase-1-plan.md) for local features and acceptance checks. See [Phase 2 verification](phase-2.md) for the live signed-app test.
