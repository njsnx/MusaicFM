#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/music-preferences-ui-tests"
mkdir -p "$output_root"
settings_root="$(mktemp -d "$output_root/settings.XXXXXX")"
fixture_root="$repo_root/build/renderer-tests/fixtures"
evidence_root="${1:-$repo_root/evidence/music-preferences}"
helper="$repo_root/build/DerivedData/Build/Products/Debug/MusaicFMPreferences.app"
link_list="$repo_root/build/DerivedData/Build/Intermediates.noindex/MusaicFM.build/Debug/MusaicFMPreferences.build/Objects-normal/arm64/MusaicFMPreferences.LinkFileList"
test_app="$output_root/MusicPreferencesUITests.app"
mkdir -p "$evidence_root"
chmod 700 "$settings_root"
trap 'rm -rf "$settings_root"' EXIT
if [[ ! -f "$fixture_root/fixture-01.png" ]]; then
    xcrun clang -fobjc-arc -framework AppKit tests/generate-fixtures.m -o "$output_root/generate-fixtures"
    "$output_root/generate-fixtures" "$fixture_root"
fi
ditto "$helper" "$test_app"
bash tests/link-native-harness.sh tests/music-preferences-ui-tests.m "$link_list" \
    "$test_app/Contents/MacOS/MusaicFMPreferences" "$output_root"
"$test_app/Contents/MacOS/MusaicFMPreferences" "$settings_root" "$fixture_root" "$evidence_root" 2>&1 \
    | tee "$evidence_root/native-ui-tests.txt"
