#!/bin/sh
set -eu
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-preferences-tests.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT HUP INT TERM
# Dependency injection is limited to fstat ownership checks. Real filesystem
# operations still run; foreign owner simulation needs neither root nor chown.
cat > "$fixture_dir/stat-wrapper.h" <<'HEADER'
#import <sys/stat.h>
int MusaicFMTestFstat(int fd, struct stat *st);
#define fstat MusaicFMTestFstat
HEADER
xcrun clang -fobjc-arc -fmodules -DDEBUG=1 -Wno-deprecated-declarations \
  -framework Foundation -framework AppKit -framework ScreenSaver -framework Security -framework LocalAuthentication \
  -I "$repo_dir/MusaicFM" -include "$fixture_dir/stat-wrapper.h" \
  "$repo_dir/tests/preferences-tests.m" "$repo_dir/MusaicFM/Preferences.m" \
  "$repo_dir/MusaicFM/Artwork.m" -o "$fixture_dir/preferences-tests"
MUSAICFM_SETTINGS_ROOT="$fixture_dir" "$fixture_dir/preferences-tests"
