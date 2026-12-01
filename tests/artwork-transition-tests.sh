#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/artwork-transition-tests"
fixture_root="$output_root/fixtures"
saver="${1:-$repo_root/build/DerivedData/Build/Products/Debug/MusaicFM.saver}"
mkdir -p "$output_root"
settings_root="$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-transition-settings.XXXXXX")"
trap 'rm -rf "$settings_root"' EXIT HUP INT TERM
chmod 700 "$settings_root"
xcrun clang -fobjc-arc -fmodules -framework AppKit tests/generate-fixtures.m -o "$output_root/generate-fixtures"
"$output_root/generate-fixtures" "$fixture_root"
xcrun clang -fobjc-arc -fmodules -framework AppKit -framework ScreenSaver -framework QuartzCore \
    tests/artwork-transition-tests.m -o "$output_root/artwork-transition-tests"
"$output_root/artwork-transition-tests" "$saver" "$fixture_root" "$settings_root" \
    | tee "$output_root/results.txt"
