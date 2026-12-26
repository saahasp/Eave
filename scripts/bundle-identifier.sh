#!/bin/bash
# Print the bundle identifier the Xcode target resolves: the public default in config/Eave.xcconfig, overridden
# by config/Signing.local.xcconfig when that ignored file sets PRODUCT_BUNDLE_IDENTIFIER (ADR 0026).
# EAVE_BUNDLE_IDENTIFIER in the environment takes precedence over both.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -n "${EAVE_BUNDLE_IDENTIFIER:-}" ]]; then
    identifier="$EAVE_BUNDLE_IDENTIFIER"
else
    identifier=""
    for file in config/Eave.xcconfig config/Signing.local.xcconfig; do
        [[ -f "$file" ]] || continue
        value="$(sed -nE 's#^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER[[:space:]]*=[[:space:]]*([^[:space:]/]+)[[:space:]]*(//.*)?$#\1#p' "$file" | tail -n 1)"
        [[ -n "$value" ]] && identifier="$value"
    done
fi
if [[ ! "$identifier" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    echo "Could not resolve a valid PRODUCT_BUNDLE_IDENTIFIER (got '$identifier')." >&2
    exit 1
fi
echo "$identifier"
