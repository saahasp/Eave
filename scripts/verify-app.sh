#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="${1:-$PWD/.build/app/release/Eave.app}"
if [[ ! -d "$bundle" ]]; then
    echo "App bundle does not exist: $bundle" >&2
    exit 2
fi
mkdir -p .build
binary="$bundle/Contents/MacOS/Eave"
fixture="$(mktemp "$PWD/.build/sandbox-fixture.XXXXXX")"
trap 'rm -f "$fixture"' EXIT
printf '%s\n' "synthetic sandbox fixture" > "$fixture"
cat "$fixture" >/dev/null
codesign --verify --strict "$bundle"
file "$binary"
xcrun vtool -show-build "$binary"

failed=0
"$binary" --verify-sandbox "$fixture" || failed=1
"$binary" --verify-sqlite || failed=1
"$binary" --verify-loopback || failed=1
account="$(uuidgen)"
for action in write read update read-updated delete absent; do
    if ! "$binary" --verify-keychain "$action" "$account"; then
        "$binary" --verify-keychain delete "$account" || true
        failed=1
        break
    fi
done
exit "$failed"
