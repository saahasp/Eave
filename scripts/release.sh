#!/bin/bash
# Build the public, ad-hoc signed Eave release and package it as a disk image (ADR 0026, docs/releasing.md).
#
# Usage: scripts/release.sh [version]
#
# The version defaults to CFBundleShortVersionString in config/Info.plist. A version argument (with or without a
# leading "v") must match it. Output: dist/Eave-<version>.dmg and dist/Eave-<version>.dmg.sha256.
#
# Environment:
#   EAVE_RELEASE_ARCHS       Architectures to build (default "arm64 x86_64").
#   EAVE_DMG_SKIP_FINDER=1   Skip the Finder window layout, for sessions without Finder automation.
#   EAVE_GOOGLE_CLIENT_ID     Optional. The maintainer's Google Desktop OAuth client ID, bundled so the release
#   EAVE_GOOGLE_CLIENT_SECRET offers one-click "Continue with Google" (ADR 0028). Set both or neither. Without them
#                             the release uses config/GoogleClient.local.xcconfig if present, else the import flow.
#   EAVE_REQUIRE_GOOGLE_CLIENT=1  Fail unless a Google client is bundled.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"

public_identifier="io.github.saahasp.eave"
archs="${EAVE_RELEASE_ARCHS:-arm64 x86_64}"

fail() { echo "release: $*" >&2; exit 1; }
step() { echo "==> $*" >&2; }

plist_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' config/Info.plist)"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' config/Info.plist)"
version="${1:-$plist_version}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || fail "'$version' is not a version like 2.6.0."
[[ "$version" == "$plist_version" ]] ||
    fail "Version $version doesn't match CFBundleShortVersionString $plist_version in config/Info.plist."

dist="$root/dist"
derived="$root/.build/release"
dmg="$dist/Eave-$version.dmg"
mkdir -p "$dist"

work="$(mktemp -d "${TMPDIR:-/tmp}/eave-release.XXXXXX")"
mounted=""
cleanup() {
    if [[ -n "$mounted" ]]; then hdiutil detach "$mounted" -quiet -force >/dev/null 2>&1 || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

# Optional bundled Google client. Validated here; the values are never printed.
google_settings=()
if [[ -n "${EAVE_GOOGLE_CLIENT_ID:-}" || -n "${EAVE_GOOGLE_CLIENT_SECRET:-}" ]]; then
    google_client="$(scripts/google-client.sh)" || fail "The Google client in the environment is invalid."
    google_settings=(EAVE_GOOGLE_CLIENT_ID="$(sed -n 1p <<<"$google_client")"
                     EAVE_GOOGLE_CLIENT_SECRET="$(sed -n 2p <<<"$google_client")")
    step "Bundling the Google client from the environment"
elif [[ -f config/GoogleClient.local.xcconfig ]]; then
    scripts/google-client.sh >/dev/null || fail "config/GoogleClient.local.xcconfig is invalid."
    step "Bundling the Google client from config/GoogleClient.local.xcconfig"
else
    step "No Google client to bundle; the release uses the import flow"
fi

# 1. Clean Release build, ad-hoc signed, no team, hardened runtime, public identifier.
step "Building Eave $version ($build_number) for $archs"
rm -rf "$derived"
xcodebuild -project Eave.xcodeproj -scheme EaveDev -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$derived" \
    ARCHS="$archs" ONLY_ACTIVE_ARCH=NO \
    PRODUCT_BUNDLE_IDENTIFIER="$public_identifier" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
    CODE_SIGN_ENTITLEMENTS=config/Eave.entitlements CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp=none \
    OTHER_SWIFT_FLAGS="\$(inherited) -file-prefix-map $PWD=." \
    OTHER_CFLAGS="\$(inherited) -ffile-prefix-map=$PWD=." \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=non-global \
    ${google_settings[@]+"${google_settings[@]}"} \
    clean build >&2
app="$derived/Build/Products/Release/Eave.app"
[[ -d "$app" ]] || fail "The build did not produce $app."

# 2. Verify the bundle before packaging it.
step "Verifying the signature, identity and entitlements"
codesign --verify --deep --strict --verbose=2 "$app" >&2
signature="$(codesign --display --verbose=4 "$app" 2>&1)"
grep -q '^Signature=adhoc$' <<<"$signature" || fail "Expected an ad-hoc signature."
grep -q '^TeamIdentifier=not set$' <<<"$signature" || fail "Expected no team identifier."
grep -q "^Identifier=$public_identifier\$" <<<"$signature" || fail "Expected the identifier $public_identifier."
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<<"$signature" || fail "Expected the hardened runtime."
[[ ! -e "$app/Contents/embedded.provisionprofile" ]] || fail "A provisioning profile was embedded."
# Source paths are remapped at compile time, so the binary must not reveal where it was built.
if LC_ALL=C grep -a -q -F -e "$PWD" -e "$HOME/" "$app/Contents/MacOS/Eave"; then
    fail "The binary contains a local path ($PWD or $HOME). Check the path remapping and strip settings."
fi
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "$public_identifier" ]] ||
    fail "Info.plist has the wrong CFBundleIdentifier."
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]] ||
    fail "Info.plist has the wrong version."
codesign --display --entitlements :- "$app" 2>/dev/null | plutil -convert xml1 -o "$work/signed.plist" -
plutil -convert xml1 -o "$work/expected.plist" config/Eave.entitlements
cmp -s "$work/signed.plist" "$work/expected.plist" ||
    fail "Signed entitlements differ from config/Eave.entitlements: $(diff "$work/expected.plist" "$work/signed.plist" || true)"
bundled_id="$(/usr/libexec/PlistBuddy -c 'Print :EaveGoogleClientID' "$app/Contents/Info.plist" 2>/dev/null || true)"
bundled_secret="$(/usr/libexec/PlistBuddy -c 'Print :EaveGoogleClientSecret' "$app/Contents/Info.plist" 2>/dev/null || true)"
if [[ -n "$bundled_id" || -n "$bundled_secret" ]]; then
    EAVE_GOOGLE_CLIENT_ID="$bundled_id" EAVE_GOOGLE_CLIENT_SECRET="$bundled_secret" scripts/google-client.sh >/dev/null ||
        fail "Info.plist has an invalid bundled Google client."
    step "Bundled Google client: yes (one-click sign-in)"
else
    [[ "${EAVE_REQUIRE_GOOGLE_CLIENT:-0}" != 1 ]] || fail "EAVE_REQUIRE_GOOGLE_CLIENT=1, but no Google client was bundled."
    step "Bundled Google client: no (import flow)"
fi
unset bundled_id bundled_secret
binary_archs="$(lipo -archs "$app/Contents/MacOS/Eave")"
for arch in $archs; do
    [[ " $binary_archs " == *" $arch "* ]] || fail "The binary lacks $arch (has $binary_archs)."
done

# 3. Stage the disk image contents and draw the background.
step "Staging the disk image"
stage="$work/stage"
mkdir -p "$stage/.background"
ditto "$app" "$stage/Eave.app"
ln -s /Applications "$stage/Applications"
# A double-click link to System Settings → Privacy & Security, scrolled to the Security section where macOS shows
# Open Anyway after Eave's first blocked launch.
allow_link="$stage/Allow Eave.webloc"
cat > "$allow_link" <<'WEBLOC'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>URL</key>
    <string>x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security</string>
</dict>
</plist>
WEBLOC
swift scripts/dmg-allow-link.swift "$allow_link" || echo "release: warning: the Allow Eave link keeps the default icon." >&2
if setfile="$(xcrun --find SetFile 2>/dev/null)"; then "$setfile" -a E "$allow_link" || true; fi
swift scripts/dmg-background.swift "$work/background.png" 1 "$version"
swift scripts/dmg-background.swift "$work/background@2x.png" 2 "$version"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$stage/.background/background.tiff" >/dev/null
if [[ -f Resources/Eave.icns ]]; then
    cp Resources/Eave.icns "$stage/.VolumeIcon.icns"
fi

# 4. Writable image, Finder layout, then compress.
volume="Eave"
[[ ! -e "/Volumes/$volume" ]] || fail "Eject the volume at /Volumes/$volume first; Finder lays out the image by name."
size_mb=$(( $(du -sm "$stage" | cut -f1) + 40 ))
hdiutil create -quiet -srcfolder "$stage" -volname "$volume" -fs HFS+ -format UDRW -size "${size_mb}m" \
    "$work/rw.dmg"
mounted="$(hdiutil attach "$work/rw.dmg" -readwrite -noverify -noautoopen |
    awk -F'\t' '/\/Volumes\// { print $NF; exit }')"
[[ -n "$mounted" && -d "$mounted" ]] || fail "Could not mount the writable image."
# Mark the volume as having a custom icon so Finder shows Eave.icns for the mounted disk.
if [[ -e "$mounted/.VolumeIcon.icns" ]] && setfile="$(xcrun --find SetFile 2>/dev/null)"; then
    "$setfile" -a C "$mounted" || true
fi

layout_finder() {
    local disk_name
    disk_name="$(basename "$mounted")"
    /usr/bin/osascript - "$disk_name" >&2 <<'APPLESCRIPT' &
on run arguments
    set diskName to item 1 of arguments
    with timeout of 60 seconds
        tell application "Finder"
            tell disk diskName
                open
                set current view of container window to icon view
                set toolbar visible of container window to false
                set statusbar visible of container window to false
                set the bounds of container window to {200, 100, 840, 648}
                set viewOptions to the icon view options of container window
                set arrangement of viewOptions to not arranged
                set icon size of viewOptions to 128
                set text size of viewOptions to 13
                set background picture of viewOptions to file ".background:background.tiff"
                set position of item "Eave.app" of container window to {170, 190}
                set position of item "Applications" of container window to {470, 190}
                set position of item "Allow Eave.webloc" of container window to {470, 400}
                update without registering applications
                delay 1
                close
            end tell
        end tell
    end timeout
end run
APPLESCRIPT
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null; do
        if (( waited >= 90 )); then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; return 1; fi
        sleep 1; waited=$((waited + 1))
    done
    wait "$pid"
}

if [[ "${EAVE_DMG_SKIP_FINDER:-0}" == 1 ]]; then
    step "Skipping the Finder layout (EAVE_DMG_SKIP_FINDER=1)"
elif layout_finder; then
    step "Applied the Finder window layout"
    [[ -f "$mounted/.DS_Store" ]] || echo "release: warning: Finder did not write a .DS_Store; the layout may not stick." >&2
else
    echo "release: warning: Finder scripting failed or isn't allowed. The image works, with Finder's default layout." >&2
    echo "release: allow Automation → Finder for this terminal, or set EAVE_DMG_SKIP_FINDER=1 to skip it." >&2
fi
if [[ -n "$mounted" ]]; then
    chmod -Rf go-w "$mounted" 2>/dev/null || true
    rm -rf "$mounted/.fseventsd" "$mounted/.Trashes" 2>/dev/null || true
    sync
    hdiutil detach "$mounted" -quiet || hdiutil detach "$mounted" -quiet -force
    mounted=""
fi

step "Compressing $dmg"
rm -f "$dmg" "$dmg.sha256"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg"
hdiutil verify -quiet "$dmg"
(cd "$dist" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
(cd "$dist" && shasum -a 256 -c "$(basename "$dmg").sha256" >&2)

step "Done: $(du -h "$dmg" | cut -f1 | tr -d ' ') · sha256 $(cut -d' ' -f1 "$dmg.sha256")"
echo "$dmg"
