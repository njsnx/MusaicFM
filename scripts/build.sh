#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
configuration="${1:-Release}"
if [[ "$configuration" != Debug && "$configuration" != Release ]]; then
  echo 'Usage: scripts/build.sh [Debug|Release]' >&2
  exit 2
fi
for scheme in MusaicFM MusaicFMPreferences; do
  xcodebuild -project MusaicFM.xcodeproj -scheme "$scheme" -configuration "$configuration" \
    -derivedDataPath build/DerivedData -destination 'generic/platform=macOS' \
    ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
done
bash scripts/package.sh "build/DerivedData/Build/Products/$configuration"
