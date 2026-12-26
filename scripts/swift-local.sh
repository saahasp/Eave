#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command_name="$1"
shift
tool_state="$PWD/.build/toolchain"
mkdir -p "$tool_state/clang"
export CLANG_MODULE_CACHE_PATH="$tool_state/clang"
if [[ "${EAVE_SWIFTPM_NO_INNER_SANDBOX:-0}" == 1 ]]; then
    set -- --disable-sandbox --build-system native "$@"
fi
exec swift "$command_name" --cache-path "$tool_state/cache" \
    --config-path "$tool_state/config" --security-path "$tool_state/security" "$@"
