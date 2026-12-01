#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/renderer-tests"
fixture_root="$output_root/fixtures"
settings_root="$output_root/settings"
evidence_root="${1:-$repo_root/evidence/macos27}"
mkdir -p "$output_root" "$settings_root" "$evidence_root"
chmod 700 "$settings_root"
xcrun clang -fobjc-arc -framework AppKit tests/generate-fixtures.m -o "$output_root/generate-fixtures"
"$output_root/generate-fixtures" "$fixture_root"
xcrun clang -fobjc-arc -framework AppKit -framework ScreenSaver tests/test-host.m -o "$output_root/test-host"
"$output_root/test-host" "$repo_root/build/DerivedData/Build/Products/Debug/MusaicFM.saver" \
    "$fixture_root" "$settings_root" "$evidence_root" | tee "$evidence_root/renderer-tests.txt"
