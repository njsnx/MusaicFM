#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-artwork-batch-preferences.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
xcrun clang -fobjc-arc -fmodules -DDEBUG=1 \
  -framework Foundation -framework AppKit -framework ScreenSaver -framework Security -framework LocalAuthentication \
  -I "$repo_dir/MusaicFM" "$repo_dir/tests/artwork-batch-preferences-tests.m" \
  "$repo_dir/MusaicFM/Preferences.m" "$repo_dir/MusaicFM/Artwork.m" \
  -o "$fixture_dir/artwork-batch-preferences-tests"
MUSAICFM_SETTINGS_ROOT="$fixture_dir" "$fixture_dir/artwork-batch-preferences-tests"
