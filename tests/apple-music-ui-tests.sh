#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/apple-music-ui-tests"
fixture_root="$repo_root/build/renderer-tests/fixtures"
settings_root="$(mktemp -d "$output_root.settings.XXXXXX")"
evidence_root="${1:-$repo_root/evidence/apple-music}"
helper="$repo_root/build/DerivedData/Build/Products/Debug/MusaicFMPreferences.app"
link_list="$repo_root/build/DerivedData/Build/Intermediates.noindex/MusaicFM.build/Debug/MusaicFMPreferences.build/Objects-normal/arm64/MusaicFMPreferences.LinkFileList"
test_app="$output_root/AppleMusicUITests.app"
mkdir -p "$output_root" "$evidence_root"
chmod 700 "$settings_root"
trap 'rm -rf "$settings_root"' EXIT
if [[ ! -f "$fixture_root/fixture-01.png" ]]; then
    xcrun clang -fobjc-arc -framework AppKit tests/generate-fixtures.m -o "$output_root/generate-fixtures"
    "$output_root/generate-fixtures" "$fixture_root"
fi
ditto "$helper" "$test_app"
bash tests/link-native-harness.sh tests/apple-music-ui-tests.m "$link_list" \
    "$test_app/Contents/MacOS/MusaicFMPreferences" "$output_root"
"$test_app/Contents/MacOS/MusaicFMPreferences" "$settings_root" "$fixture_root" "$evidence_root" \
    | tee "$evidence_root/native-ui-tests.txt"
