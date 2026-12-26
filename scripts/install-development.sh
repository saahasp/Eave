#!/bin/bash
set -euo pipefail

verify_development_app() {
    local app="$1"
    codesign --verify --strict --test-requirement="=identifier \"$bundle_identifier\" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.2] exists" "$app"
    test -f "$app/Contents/embedded.provisionprofile"
}

signing_identity() {
    codesign --display --verbose=4 "$1" 2>&1 |
        awk '/^TeamIdentifier=/ { print } /^Authority=/ && !seen++ { print }'
}

signed_entitlements() {
    codesign --display --entitlements :- "$1" 2>/dev/null |
        plutil -convert xml1 -o - -
}

script_dir="$(cd "$(dirname "$0")" && pwd)"
# The identifier the development build is configured with: the public default or the local override (ADR 0026).
bundle_identifier="$("$script_dir/bundle-identifier.sh")"
destination="$HOME/Applications/Eave.app"
source_app=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --from-built)
            [[ $# -ge 2 ]] || exit 2
            source_app="$2"
            shift 2
            ;;
        --destination)
            [[ $# -ge 2 ]] || exit 2
            destination="$2"
            shift 2
            ;;
        *)
            echo "Usage: $0 [--from-built /path/to/Eave.app] [--destination /existing/path/Eave.app]" >&2
            exit 2
            ;;
    esac
done
if [[ "$destination" != "$HOME/Applications/Eave.app" && ! -d "$destination" ]]; then
    echo "An alternate destination must point to an existing Eave bundle." >&2
    exit 1
fi
if [[ -z "$source_app" ]]; then
    source_app="$("$script_dir/build-development.sh" Debug | tee /dev/stderr | tail -n 1)"
fi

verify_development_app "$source_app"
if pgrep -x Eave >/dev/null; then
    echo "Quit Eave before installing an update." >&2
    exit 1
else
    result=$?
    if [[ $result != 1 ]]; then
        echo "Could not confirm Eave is closed." >&2
        exit 1
    fi
fi

applications="$(dirname "$destination")"
mkdir -p "$applications"
staging="$applications/.eave-install"
if ! mkdir "$staging"; then
    echo "Could not start installation. Check for another installer or a recovery copy in $staging." >&2
    exit 1
fi

cleanup() {
    local result=$?
    if [[ $result != 0 && -e "$staging/previous.app" ]]; then
        if [[ -e "$destination" || -L "$destination" ]] || ! mv "$staging/previous.app" "$destination"; then
            echo "Restore the previous bundle from $staging/previous.app." >&2
            return 1
        fi
    fi
    rm -rf "$staging"
    return "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ -L "$destination" || ! -d "$destination" ]]; then
        echo "Expected an existing app bundle at $destination." >&2
        exit 1
    fi
    verify_development_app "$destination"
    if [[ "$(signing_identity "$source_app")" != "$(signing_identity "$destination")" ]]; then
        echo "The update has a different signing identity or team." >&2
        exit 1
    fi
    signed_entitlements "$source_app" > "$staging/new.plist"
    signed_entitlements "$destination" > "$staging/current.plist"
    if ! cmp -s "$staging/new.plist" "$staging/current.plist"; then
        # Permit only entitlement additions whose values match the reviewed project configuration.
        for key in com.apple.security.device.camera com.apple.security.automation.apple-events com.apple.security.scripting-targets com.apple.security.personal-information.location; do
            if /usr/libexec/PlistBuddy -c "Print :$key" "$staging/current.plist" >/dev/null 2>&1; then
                continue
            fi
            /usr/libexec/PlistBuddy -x -c "Print :$key" "$staging/new.plist" > "$staging/new-value.plist"
            /usr/libexec/PlistBuddy -x -c "Print :$key" "$script_dir/../config/EaveDevelopment.entitlements" > "$staging/expected-value.plist"
            if ! cmp -s "$staging/new-value.plist" "$staging/expected-value.plist"; then
                echo "The update has an unexpected value for $key." >&2
                exit 1
            fi
            /usr/libexec/PlistBuddy -c "Delete :$key" "$staging/new.plist"
        done
        plutil -convert xml1 "$staging/new.plist"
        if ! cmp -s "$staging/new.plist" "$staging/current.plist"; then
            echo "The update has other differences in its signed entitlements." >&2
            exit 1
        fi
    fi
fi

ditto "$source_app" "$staging/Eave.app"
verify_development_app "$staging/Eave.app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
mv "$staging/Eave.app" "$destination"
echo "Installed $destination"
