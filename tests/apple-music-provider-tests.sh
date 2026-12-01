#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-apple-music-provider-tests.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
# Preferences is implemented in the fixture. Never link personal defaults,
# Keychain, live-library authorization, or provider credentials into this test.
xcrun clang -fobjc-arc -fmodules -DDEBUG=1 \
  -framework Foundation -framework AppKit -framework ScriptingBridge \
  -framework CoreServices -framework CoreGraphics -framework ImageIO \
  -I "$repo_dir/MusaicFM" \
  "$repo_dir/tests/apple-music-provider-tests.m" \
  "$repo_dir/MusaicFM/AppleMusicLibrary.m" \
  "$repo_dir/MusaicFM/AppleMusicArtworkStore.m" "$repo_dir/MusaicFM/Artwork.m" \
  -o "$fixture_dir/apple-music-provider-tests"
"$fixture_dir/apple-music-provider-tests" "$fixture_dir"
