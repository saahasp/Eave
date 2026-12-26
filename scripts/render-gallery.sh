#!/bin/bash
# Render the real SwiftUI surfaces with synthetic data into PNGs, for visual review without Screen Recording.
#
# Usage: scripts/render-gallery.sh [output-dir]   (default: .build/render-gallery)
#
# Builds the ad-hoc bundle with scripts/build.sh, then runs a copy of it that is re-signed without the sandbox
# entitlement and with its own bundle ID (<bundle ID>.render-gallery). The copy can't reach the real
# app's sandbox container, defaults domain or Keychain items, and the --render-gallery mode uses only in-memory
# fixtures and a temporary store besides. A small interposer pins the wall clock to a fixed Tuesday morning in
# New York and replaces the account's full name, so renders are deterministic and contain no personal data.
set -euo pipefail
cd "$(dirname "$0")/.."

output="${1:-$PWD/.build/render-gallery}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"

gallery_now="${EAVE_GALLERY_NOW:-2026-10-13 10:30:00}"
gallery_zone="${EAVE_GALLERY_TZ:-America/New_York}"

bundle="$(scripts/build.sh release | tail -n 1)"
gallery_identifier="$(scripts/bundle-identifier.sh).render-gallery"
[[ -d "$bundle" ]] || { echo "Build did not produce an app bundle." >&2; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/eave-render-gallery.XXXXXX")"
trap 'rm -rf "$work"' EXIT
copy="$work/Eave Render Gallery.app"
cp -R "$bundle" "$copy"
rm -f "$copy/Contents/embedded.provisionprofile"
plutil -replace CFBundleIdentifier -string "$gallery_identifier" "$copy/Contents/Info.plist"
plutil -replace CFBundleName -string "Eave Render Gallery" "$copy/Contents/Info.plist"
# No entitlements: unsandboxed, so it can write the output directory, and isolated by its own identifier.
codesign --force --sign - --identifier "$gallery_identifier" "$copy"

clang -dynamiclib -O2 -framework CoreFoundation -framework Foundation \
    -o "$work/gallery-clock.dylib" scripts/gallery-clock.c
target="$(TZ="$gallery_zone" date -j -f "%Y-%m-%d %H:%M:%S" "$gallery_now" +%s)"
offset=$(( target - $(date +%s) ))

for appearance in light dark; do
    TZ="$gallery_zone" EAVE_GALLERY_CLOCK_OFFSET="$offset" DYLD_INSERT_LIBRARIES="$work/gallery-clock.dylib" \
        "$copy/Contents/MacOS/Eave" --render-gallery "$output" --appearance "$appearance"
done
