#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-provider-tests.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
xcrun clang -fobjc-arc -fmodules -framework Foundation -I "$repo_dir/MusaicFM" \
  "$repo_dir/tests/provider-fixtures.m" \
  "$repo_dir/MusaicFM/Manager.m" "$repo_dir/MusaicFM/Factory.m" \
  "$repo_dir/MusaicFM/Parser.m" "$repo_dir/MusaicFM/Artwork.m" \
  -o "$fixture_dir/provider-fixtures"
"$fixture_dir/provider-fixtures"
