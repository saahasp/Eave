#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-Debug}"
case "$configuration" in
    Debug|Release) ;;
    *) echo "Usage: $0 [Debug|Release]" >&2; exit 2 ;;
esac
xcodebuild -project Eave.xcodeproj -scheme EaveDev \
    -configuration "$configuration" -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PWD/.build/xcode" -allowProvisioningUpdates build
app="$PWD/.build/xcode/Build/Products/$configuration/Eave.app"
codesign --verify --strict "$app"
test -f "$app/Contents/embedded.provisionprofile"
echo "$app"
