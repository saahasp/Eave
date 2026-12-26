# Releasing Eave

Eave is distributed for free as an ad-hoc signed disk image on [GitHub Releases](https://github.com/saahasp/Eave/releases). It is not notarized, so macOS asks people to confirm the first launch of each version. [ADR 0026](adr/0026-public-distribution.md) records why, and what ad-hoc signing changes.

## Installing Eave

These steps are for people downloading Eave. They can be reused as written in the README and on the website.

**Requirements:** macOS 26 or later. Any Mac works. The notch features need a Mac with a notch; other Macs get the menu bar and dashboard.

1. Download `Eave-<version>.dmg` from the [latest release](https://github.com/saahasp/Eave/releases/latest).
2. Open the disk image and drag **Eave** onto **Applications**.
3. Eject the disk image, then open Eave from your Applications folder.
4. macOS shows "Apple could not verify 'Eave' is free of malware". This is expected, because Eave is free and isn't notarized by Apple. Click **Done**. (Don't click **Move to Trash**.)
5. Open **System Settings → Privacy & Security**. Scroll down to **Security**, where it says "Eave was blocked to protect your Mac", and click **Open Anyway**.
6. Confirm with Touch ID or your login password, then click **Open Anyway** in the dialog that follows.

Eave now opens normally. When you install a new version, steps 4 to 6 come back once for that version.

On macOS 15 and later, Control-clicking the app and choosing **Open** no longer skips this check, so use **Open Anyway** in System Settings.

### After an update

If you connected Google or Canvas, macOS may ask whether Eave may use an item saved in your login keychain the first time the new version reads it. Enter your login password and click **Always Allow**. If you click **Deny**, Eave shows that source as disconnected and you can connect it again.

Your tasks, settings and focus history are kept when you replace the app.

### Checking the download (optional)

Each release also has `Eave-<version>.dmg.sha256`. With both files in the same folder, run this in Terminal:

```sh
shasum -a 256 -c Eave-<version>.dmg.sha256
```

It prints `Eave-<version>.dmg: OK` when the image matches the one the release built.

If you've checked the hash and prefer Terminal to System Settings, you can clear the quarantine flag instead of steps 4 to 6:

```sh
xattr -dr com.apple.quarantine /Applications/Eave.app
```

### Uninstalling

Quit Eave and move it from Applications to the Trash. Its data stays in `~/Library/Containers/io.github.saahasp.eave` until you remove that folder too. Saved Google and Canvas credentials are login keychain items named `io.github.saahasp.eave.google.read.v1` and `io.github.saahasp.eave.canvas`, which you can delete in Keychain Access.

### Updates

Eave doesn't check for updates. Watch the repository's releases on GitHub (**Watch → Custom → Releases**) to hear about new versions, then download the new disk image and replace the app.

## Cutting a release

### Prepare

1. Update `CFBundleShortVersionString` and increase `CFBundleVersion` in `config/Info.plist`. The release version is the short version string. The tag must match it.
2. Update the milestone note and README as usual, and run `./scripts/test.sh`.
3. Follow [git-workflow.md](git-workflow.md) to review the commit and confirm the destination.

### Build locally (optional, recommended)

```sh
./scripts/release.sh            # or ./scripts/release.sh 2.7.0
```

The script:

- Builds the `EaveDev` scheme in Release from a clean `.build/release` folder, universal (arm64 and x86_64), with the public identifier `io.github.saahasp.eave`, an ad-hoc signature (`CODE_SIGN_IDENTITY=-`, no team, no profile), the hardened runtime and `config/Eave.entitlements`. Command-line settings override `config/Signing.local.xcconfig`, so your personal identifier and team never reach a public build.
- Remaps the checkout path in compiled source paths (`-file-prefix-map`) and strips debug symbols (`STRIP_STYLE=non-global`), so the binary doesn't reveal your home folder or user name. The script fails if the path still appears in the binary.
- Verifies `codesign --verify --deep --strict`, an ad-hoc signature with no team, the hardened runtime, the bundle identifier and version, signed entitlements identical to `config/Eave.entitlements`, and both architectures.
- Bundles the optional Google Desktop OAuth client for one-click **Continue with Google** ([ADR 0028](adr/0028-one-click-google-sign-in.md)) from `EAVE_GOOGLE_CLIENT_ID` and `EAVE_GOOGLE_CLIENT_SECRET` when they're set, else from the ignored `config/GoogleClient.local.xcconfig` when it exists, else not at all (the release then shows the import flow). It validates the pair, checks the built Info.plist, and logs only `Bundled Google client: yes` or `no`, never the values. Set `EAVE_REQUIRE_GOOGLE_CLIENT=1` to make a missing client an error.
- Draws the background with `scripts/dmg-background.swift`, lays out the Finder window with AppleScript, and writes `dist/Eave-<version>.dmg` (UDZO) and `dist/Eave-<version>.dmg.sha256`.

The Finder layout needs **System Settings → Privacy & Security → Automation → Finder** for the terminal you run it from. macOS asks the first time. If Finder scripting is unavailable, the script warns and continues with Finder's default layout. Set `EAVE_DMG_SKIP_FINDER=1` to skip it deliberately. `EAVE_RELEASE_ARCHS=arm64` builds for Apple silicon only.

Check the image before tagging: open it, confirm the window shows the app, the Applications link and the background, and drag a copy to a scratch folder to launch it. Don't install it over your development copy. It has a different bundle identifier, so it would run alongside yours with its own empty data.

### Tag and publish

```sh
git tag -a v2.7.0 -m "Eave 2.7.0 · Easy Setup"
git push --atomic origin refs/heads/main:refs/heads/main refs/tags/v2.7.0:refs/tags/v2.7.0
```

Pushing a `v*` tag runs `.github/workflows/release.yml` on a `macos-26` runner. It selects the newest Xcode on the image, checks that the tag matches `config/Info.plist`, runs the tests, runs `scripts/release.sh`, and attaches the DMG and its `.sha256` to the release for the tag. It creates the release with the tag's annotation as notes if one doesn't exist, and replaces the files if it does. It uses the workflow's `GITHUB_TOKEN`, plus the optional `EAVE_GOOGLE_CLIENT_ID` and `EAVE_GOOGLE_CLIENT_SECRET` repository secrets for the bundled Google client. Without those secrets the image still builds, with the import flow. **Run workflow** on the Actions tab builds the image as a workflow artifact without publishing anything.

Afterwards, edit the release notes on GitHub if needed, and link the first-launch steps above.

### If CI can't build it

GitHub's hosted images can lag new Xcode releases, and the workflow stops with an error if the newest Xcode on the runner has an SDK older than macOS 26. Build locally and upload the files yourself:

```sh
./scripts/release.sh
gh release create v2.7.0 dist/Eave-2.7.0.dmg dist/Eave-2.7.0.dmg.sha256 --verify-tag --generate-notes --title "Eave 2.7.0"
```

If the release already has a `.dmg` when the tag's workflow runs, the workflow skips its own build, so a locally uploaded image is never replaced.

Use `gh release upload v2.7.0 dist/Eave-2.7.0.dmg dist/Eave-2.7.0.dmg.sha256 --clobber` if the release already exists.

## The bundled Google client

Release builds can carry the maintainer's Google Desktop OAuth client so people connect Google with one button. [google-oauth-maintainer.md](google-oauth-maintainer.md) covers creating the Google Cloud project, the consent screen, publishing and verification. Once the client exists:

1. Add the repository secrets `EAVE_GOOGLE_CLIENT_ID` and `EAVE_GOOGLE_CLIENT_SECRET` (**Settings → Secrets and variables → Actions**).
2. For local releases, copy `config/GoogleClient.local.xcconfig.example` to `config/GoogleClient.local.xcconfig` and fill it in, or export the two variables.
3. Build with `EAVE_REQUIRE_GOOGLE_CLIENT=1 ./scripts/release.sh` and confirm the log says `Bundled Google client: yes`.
4. Run `./scripts/check-public.sh --untracked --strict`. It fails on a real-looking client ID, a `GOCSPX-` secret or a literal `EAVE_GOOGLE_CLIENT_*` assignment in any file git would publish.

The client secret of a Desktop app isn't confidential (it ships in every copy and Google's installed-app flow relies on PKCE), but keep it out of git, logs and screenshots anyway. `scripts/build.sh` and Xcode builds pick up the same local file, so a development build can test one-click sign-in too.

## Development builds and the bundle identifier

The tracked `config/Eave.xcconfig` sets the public identifier. Development signing settings live in the ignored `config/Signing.local.xcconfig`, which `config/Signing.local.xcconfig.example` documents:

```
DEVELOPMENT_TEAM = <your team ID>
PRODUCT_BUNDLE_IDENTIFIER = com.example.eave   // optional
```

A maintainer who used a personal identifier before 2.6 sets it here, so that development build keeps its container, Keychain items and privacy grants. `./scripts/build-development.sh`, `./scripts/build.sh` and `./scripts/install-development.sh` use the identifier this file resolves to (`scripts/bundle-identifier.sh` prints it). In code, `AppIdentity` in `EavePlatform` derives Keychain service names, Logger subsystems and queue labels from the running bundle's identifier.
