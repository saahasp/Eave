#!/bin/bash
# Resolve the optional bundled Google Desktop OAuth client (ADR 0028) and print it for build scripts.
#
# Usage: scripts/google-client.sh
#
# Reads EAVE_GOOGLE_CLIENT_ID and EAVE_GOOGLE_CLIENT_SECRET from the environment, falling back to the ignored
# config/GoogleClient.local.xcconfig. Prints nothing when no client is configured, or two lines (ID, then secret)
# when one is. Exits 2 when a client is half-configured or malformed. Never echo the output into logs.
set -euo pipefail
cd "$(dirname "$0")/.."

local_value() {
    local file="config/GoogleClient.local.xcconfig"
    [[ -f "$file" ]] || return 0
    # The last assignment wins, as in Xcode. Strip // comments and surrounding whitespace.
    sed -n -E "s/^[[:space:]]*$1[[:space:]]*=(.*)\$/\\1/p" "$file" | tail -n 1 | sed -E 's#//.*$##; s/^[[:space:]]+//; s/[[:space:]]+$//'
}

id="${EAVE_GOOGLE_CLIENT_ID:-}"
secret="${EAVE_GOOGLE_CLIENT_SECRET:-}"
if [[ -z "$id" && -z "$secret" ]]; then
    id="$(local_value EAVE_GOOGLE_CLIENT_ID)"
    secret="$(local_value EAVE_GOOGLE_CLIENT_SECRET)"
fi

[[ -z "$id" && -z "$secret" ]] && exit 0
fail() { echo "google-client: $*" >&2; exit 2; }
[[ -n "$id" && -n "$secret" ]] || fail "Set both EAVE_GOOGLE_CLIENT_ID and EAVE_GOOGLE_CLIENT_SECRET, or neither."
[[ "$id" =~ ^[A-Za-z0-9._-]+\.apps\.googleusercontent\.com$ ]] ||
    fail "EAVE_GOOGLE_CLIENT_ID must be a Desktop client ID ending in .apps.googleusercontent.com."
[[ "$secret" =~ ^[A-Za-z0-9._-]+$ ]] || fail "EAVE_GOOGLE_CLIENT_SECRET has unexpected characters."
[[ "$id" != YOUR_* && "$secret" != YOUR_* ]] || fail "Replace the YOUR_… placeholders with your client's values."
(( ${#id} <= 256 && ${#secret} <= 256 )) || fail "The client ID or secret is too long."
printf '%s\n%s\n' "$id" "$secret"
