#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
case "$configuration" in
    debug|release) ;;
    *) echo "Usage: $0 [debug|release]" >&2; exit 2 ;;
esac

entitlements="${EAVE_SIGN_ENTITLEMENTS:-config/Eave.entitlements}"
profile="${EAVE_PROVISIONING_PROFILE:-}"
identity="${EAVE_SIGN_IDENTITY:--}"
if [[ -n "$profile" && "$identity" == "-" ]]; then
    echo "A provisioning profile requires a matching signing identity." >&2
    exit 2
fi

bundle_identifier="$(scripts/bundle-identifier.sh)"
# Optional bundled Google client (ADR 0028), from the environment or config/GoogleClient.local.xcconfig.
google_client="$(scripts/google-client.sh)"
scripts/swift-local.sh build --configuration "$configuration" --product Eave
bin_dir="$(scripts/swift-local.sh build --configuration "$configuration" --show-bin-path)"
output="$PWD/.build/app/$configuration"
bundle="$output/Eave.app"
mkdir -p "$output"
staging="$(mktemp -d "$output/staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
staged_bundle="$staging/Eave.app"
mkdir -p "$staged_bundle/Contents/MacOS" "$staged_bundle/Contents/Resources"
install -m 755 "$bin_dir/Eave" "$staged_bundle/Contents/MacOS/Eave"
install -m 644 Resources/Eave.icns "$staged_bundle/Contents/Resources/Eave.icns"
xcrun actool Resources/Assets.xcassets --compile "$staged_bundle/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --accent-color AccentColor \
    --output-partial-info-plist "$staging/assets.plist" --output-format human-readable-text > /dev/null
cp config/Info.plist "$staged_bundle/Contents/Info.plist"
# Xcode expands $(PRODUCT_BUNDLE_IDENTIFIER) in Info.plist. This SwiftPM bundle substitutes the resolved value.
plutil -replace CFBundleIdentifier -string "$bundle_identifier" "$staged_bundle/Contents/Info.plist"
plutil -replace CFBundleURLTypes.0.CFBundleURLName -string "$bundle_identifier" "$staged_bundle/Contents/Info.plist"
# Xcode also expands $(EAVE_GOOGLE_CLIENT_ID) and $(EAVE_GOOGLE_CLIENT_SECRET). Fill them, or drop the keys.
if [[ -n "$google_client" ]]; then
    plutil -replace EaveGoogleClientID -string "$(sed -n 1p <<<"$google_client")" "$staged_bundle/Contents/Info.plist"
    plutil -replace EaveGoogleClientSecret -string "$(sed -n 2p <<<"$google_client")" "$staged_bundle/Contents/Info.plist"
else
    plutil -remove EaveGoogleClientID "$staged_bundle/Contents/Info.plist"
    plutil -remove EaveGoogleClientSecret "$staged_bundle/Contents/Info.plist"
fi
if [[ -n "$profile" ]]; then
    install -m 644 "$profile" "$staged_bundle/Contents/embedded.provisionprofile"
fi
plutil -lint "$staged_bundle/Contents/Info.plist" "$entitlements"
codesign --force --sign "$identity" --identifier "$bundle_identifier" \
    --entitlements "$entitlements" "$staged_bundle"
codesign --verify --strict "$staged_bundle"
rm -rf "$bundle"
mv "$staged_bundle" "$bundle"
echo "$bundle"
