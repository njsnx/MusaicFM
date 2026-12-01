#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output_root="$repo_root/build/preferences-ui-tests"
fixture_root="$repo_root/build/renderer-tests/fixtures"
settings_root="$output_root/settings"
evidence_root="${1:-$repo_root/evidence/macos27}"
helper="$repo_root/build/DerivedData/Build/Products/Debug/MusaicFMPreferences.app"
link_list="$repo_root/build/DerivedData/Build/Intermediates.noindex/MusaicFM.build/Debug/MusaicFMPreferences.build/Objects-normal/arm64/MusaicFMPreferences.LinkFileList"
test_app="$output_root/PreferencesUITests.app"
mkdir -p "$output_root" "$settings_root" "$evidence_root"
chmod 700 "$settings_root"
if [[ ! -f "$fixture_root/fixture-01.png" ]]; then
    xcrun clang -fobjc-arc -framework AppKit tests/generate-fixtures.m -o "$output_root/generate-fixtures"
    "$output_root/generate-fixtures" "$fixture_root"
fi
# Test executable links the exact current helper objects, while copied resources keep
# bundle-based localization and NSWindowController nib loading identical to the app.
ditto "$helper" "$test_app"
bash tests/link-native-harness.sh tests/preferences-ui-tests.m "$link_list" \
    "$test_app/Contents/MacOS/MusaicFMPreferences" "$output_root"
"$test_app/Contents/MacOS/MusaicFMPreferences" "$fixture_root" "$settings_root" "$evidence_root" \
    | tee "$evidence_root/preferences-ui-tests.txt"
