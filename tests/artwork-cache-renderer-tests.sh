#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/artwork-cache-renderer-tests"
mkdir -p "$output_root"
xcrun clang -fobjc-arc -fmodules -framework AppKit -framework ScreenSaver -framework QuartzCore \
    tests/artwork-cache-renderer-tests.m -o "$output_root/artwork-cache-renderer-tests"
if [[ "${1:-}" == "--compile-only" ]]; then
    echo "Artwork cache renderer harness compiled; no saver loaded or provider run."
    exit 0
fi
saver="${1:-$repo_root/build/DerivedData/Build/Products/Debug/MusaicFM.saver}"
settings_root="$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-cache-renderer-settings.XXXXXX")"
trap 'rm -rf "$settings_root"' EXIT HUP INT TERM
chmod 700 "$settings_root"
"$output_root/artwork-cache-renderer-tests" "$saver" "$settings_root" | tee "$output_root/results.txt"
