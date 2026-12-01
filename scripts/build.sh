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
# Sign outside cloud-managed workspaces: File Provider can attach FinderInfo
# to bundle folders after copying and invalidate otherwise valid signatures.
staging=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
package="$staging/MusaicFM-macOS27"
mkdir "$package"
for product in MusaicFM.saver MusaicFMPreferences.app; do
  target="$package/$product"
  ditto --noextattr --norsrc "build/DerivedData/Build/Products/$configuration/$product" "$target"
  if [[ "$product" == MusaicFMPreferences.app ]]; then
    codesign --force --options runtime --entitlements MusaicFMPreferences/MusaicFMPreferences.entitlements --sign "${MUSAICFM_SIGN_IDENTITY:--}" "$target"
  else
    codesign --force --sign "${MUSAICFM_SIGN_IDENTITY:--}" "$target"
  fi
  codesign --verify --strict "$target"
done
ditto -c -k --keepParent --norsrc "$package" build/MusaicFM-macOS27.zip
printf '\nBuilt signed macOS 27 archive: %s/build/MusaicFM-macOS27.zip\n' "$repo_root"
