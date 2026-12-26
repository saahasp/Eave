#!/bin/bash
# Marketing screenshots for the landing page (site/assets/shots) and README (docs/assets/screenshots).
#
# Usage: scripts/make-shots.sh
#
# Renders the island surfaces with scripts/render-gallery.sh (offscreen, synthetic fixtures, an isolated bundle ID;
# it never touches the installed app or its data) at 2.5x for open panels (a 640-point panel fills 1600 of the 2400
# pixels) and 4x for the closed island, then composes each onto a procedurally generated dark desktop with
# scripts/compose-shots.swift. The setup quick start is composed as a window under the menu bar; the guided tour
# renders already include a desktop and are only scaled. No downloaded
# images. WebP copies are written when cwebp is installed.
set -euo pipefail
cd "$(dirname "$0")/.."

site="site/assets/shots"
readme="docs/assets/screenshots"
mkdir -p "$site" "$readme"

work="$(mktemp -d "${TMPDIR:-/tmp}/eave-make-shots.XXXXXX")"
trap 'rm -rf "$work"' EXIT

xcrun swiftc -O -o "$work/compose" scripts/compose-shots.swift

# shot name | gallery surface | palette
open_shots=(
    "hero-open-music|notch-island-music|violet"
    "open-focus|notch-island-focus|indigo"
    "open-music|notch-island-music|ember"
    "open-calendar|notch-calendar|teal"
    "open-shelf|notch-shelf-shot|indigo"
    "open-clipboard|notch-clipboard-shot|violet"
    "open-notes|notch-notes|ember"
    "open-system|notch-system|teal"
)
compact_shots=(
    "compact-timer|notch-island-compact-timer|indigo"
    "compact-music|notch-island-compact-music|violet"
    "peek-meeting|notch-island-peek-meeting|teal"
    "peek-track|notch-island-peek-track-shot|ember"
    "privacy-redacted|notch-island-peek-private|indigo"
)
# The 720 × 600 quick-start window at 2.5x, drawn at 2x so it sits on the desktop with room around it.
window_shots=(
    "setup-welcome|setup-welcome|indigo"
    "setup-notch|setup-notch|teal"
    "setup-google|setup-google|indigo"
    "setup-extras|setup-extras-canvas|ember"
    "setup-finish|setup-finish|violet"
)
# Guided tour steps: the gallery draws each one over its own synthetic 1512 × 982 desktop (menu bar, window and
# island), so these are rendered at 2x and scaled to 2400 pixels wide rather than composed.
desktop_shots=(
    "tour-notch|tour-1-notch"
    "tour-modules|tour-3-modules"
    "tour-command-bar|tour-5-command-bar"
)

surfaces() { local IFS=,; local list=(); for shot in "$@"; do list+=("$(cut -d'|' -f2 <<<"$shot")"); done; echo "${list[*]}"; }

render() { # scale, output dir, shots...
    local scale="$1" dir="$2"; shift 2
    mkdir -p "$dir"
    EAVE_GALLERY_SCALE="$scale" EAVE_GALLERY_ONLY="$(surfaces "$@")" scripts/render-gallery.sh "$dir" >/dev/null
}

compose() { # render scale, point scale, canvas, extra flags, render dir, shots...
    local scale="$1" points="$2" canvas="$3" flags="$4" dir="$5"; shift 5
    for shot in "$@"; do
        IFS='|' read -r name surface palette <<<"$shot"
        # shellcheck disable=SC2086 # flags is empty or a single word
        "$work/compose" "$dir/$surface-dark.png" "$site/$name.png" --canvas "$canvas" \
            --render-scale "$scale" --point-scale "$points" --palette "$palette" $flags >/dev/null
        if command -v cwebp >/dev/null; then
            cwebp -quiet -q 90 -m 6 "$site/$name.png" -o "$site/$name.webp"
        fi
    done
}

render 2.5 "$work/open" "${open_shots[@]}" "${window_shots[@]}"
render 4 "$work/compact" "${compact_shots[@]}"
render 2 "$work/desktop" "${desktop_shots[@]}"
compose 2.5 2.5 2400x1500 "" "$work/open" "${open_shots[@]}"
compose 4 4 2400x700 "" "$work/compact" "${compact_shots[@]}"
compose 2.5 2 2400x1500 --window "$work/open" "${window_shots[@]}"
for shot in "${desktop_shots[@]}"; do
    IFS='|' read -r name surface <<<"$shot"
    sips -s format png --resampleWidth 2400 "$work/desktop/$surface-dark.png" --out "$site/$name.png" >/dev/null
    if command -v cwebp >/dev/null; then
        cwebp -quiet -q 90 -m 6 "$site/$name.png" -o "$site/$name.webp"
    fi
done

for name in hero-open-music open-music open-focus compact-timer peek-meeting; do
    cp "$site/$name.png" "$readme/$name.png"
done

ls -lh "$site" "$readme"
