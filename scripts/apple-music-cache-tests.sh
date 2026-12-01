#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-artwork-cache-tests.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
xcrun clang -fobjc-arc -fmodules -I "$repo_dir/MusaicFM" \
  -Dwrite=MusaicFMFixtureWrite -c "$repo_dir/MusaicFM/AppleMusicArtworkStore.m" \
  -o "$fixture_dir/artwork-store.o"
xcrun clang -fobjc-arc -fmodules -framework Foundation -framework ImageIO \
  -framework CoreGraphics -framework UniformTypeIdentifiers -I "$repo_dir/MusaicFM" \
  "$repo_dir/scripts/apple-music-cache-tests.m" "$fixture_dir/artwork-store.o" \
  -o "$fixture_dir/apple-music-cache-tests"
"$fixture_dir/apple-music-cache-tests"
