#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/build/swift-migration/verification"
mkdir -p "$output"

run_check() {
  local name=$1
  shift
  printf 'Checking %s...\n' "$name"
  if "$@" > "$output/$name.txt" 2>&1; then
    printf 'PASS %s\n' "$name"
  else
    tail -n 60 "$output/$name.txt" >&2
    printf 'FAIL %s (full log: %s/%s.txt)\n' "$name" "$output" "$name" >&2
    return 1
  fi
}

run_check swift-core xcrun swift test --package-path MusaicCore
run_check debug-build bash scripts/build.sh Debug
run_check providers bash tests/provider-tests.sh
run_check preferences bash tests/run-preferences-tests.sh
run_check music-preferences bash tests/apple-music-preferences-tests.sh
run_check music-provider bash tests/apple-music-provider-tests.sh
run_check music-image-cache bash scripts/apple-music-cache-tests.sh
run_check batch-preferences bash tests/artwork-batch-preferences-tests.sh
run_check source-cache bash tests/source-artwork-cache-tests.sh
run_check source-cache-review bash tests/source-cache-review-tests.sh
run_check renderer bash tests/run-renderer-tests.sh "$output/renderer"
run_check settings-launcher bash tests/settings-launcher-tests.sh "$output/settings-launcher"
run_check batch-renderer bash tests/artwork-batch-renderer-tests.sh
run_check transitions bash tests/artwork-transition-tests.sh
run_check cache-renderer bash tests/artwork-cache-renderer-tests.sh
run_check legacy-settings-ui bash tests/music-preferences-ui-tests.sh "$output/legacy-settings"
run_check legacy-music-ui bash tests/apple-music-ui-tests.sh "$output/legacy-music"
run_check legacy-auth-ui bash tests/run-preferences-ui-tests.sh "$output/legacy-auth"
run_check swift-companion bash tests/swift-companion-tests.sh "$output/swift-companion"
run_check release-build bash scripts/build.sh Release
printf 'All migration checks passed. Logs: %s\n' "$output"
