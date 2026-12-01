#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-source-review.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
mkdir -m 700 "$fixture_dir/settings"
xcrun clang -fobjc-arc -fmodules -DDEBUG=1 -Wno-deprecated-declarations \
  -framework Foundation -framework AppKit -framework ScreenSaver -framework Security -framework LocalAuthentication \
  -framework ImageIO -framework CoreGraphics -I "$repo_dir/MusaicFM" \
  "$repo_dir/tests/source-cache-review-tests.m" "$repo_dir/MusaicFM/Preferences.m" \
  "$repo_dir/MusaicFM/Artwork.m" "$repo_dir/MusaicFM/AppleMusicArtworkStore.m" \
  -o "$fixture_dir/source-cache-review-tests"
MUSAICFM_SETTINGS_ROOT="$fixture_dir/settings" MUSAICFM_READ_SHARED_SNAPSHOT=0 "$fixture_dir/source-cache-review-tests"
