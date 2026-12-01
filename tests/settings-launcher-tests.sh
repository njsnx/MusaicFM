#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output="$repo_root/build/settings-launcher-tests"
evidence="${1:-$output/evidence}"
saver="${2:-$repo_root/build/DerivedData/Build/Products/Debug/MusaicFM.saver}"
mkdir -p "$output" "$evidence"
settings="$(mktemp -d "$output/settings.XXXXXX")"
chmod 700 "$settings"
trap 'rm -rf "$settings"' EXIT
xcrun clang -fobjc-arc -fmodules -mmacosx-version-min=27.0 \
    -framework AppKit -framework ScreenSaver tests/settings-launcher-tests.m \
    -o "$output/settings-launcher-tests"
"$output/settings-launcher-tests" "$saver" "$settings" "$evidence" \
    2>&1 | tee "$evidence/results.txt"
