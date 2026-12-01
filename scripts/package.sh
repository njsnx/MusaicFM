#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
products=${1:?Pass the directory containing both built products}
# Sign outside cloud-managed workspaces: File Provider can attach FinderInfo
# to bundle folders after copying and invalidate otherwise valid signatures.
staging=$(mktemp -d "${TMPDIR:-/tmp}/musaicfm-package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
package="$staging/MusaicFM-macOS27"
mkdir "$package"
cp LICENSE "$package/LICENSE"
sd_license="build/DerivedData/SourcePackages/checkouts/SDWebImage/LICENSE"
cp "$sd_license" "$package/SDWebImage-LICENSE"
identity=${MUSAICFM_SIGN_IDENTITY:--}
sign_args=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then
  sign_args+=(--timestamp)
fi
for product in MusaicFM.saver MusaicFMPreferences.app; do
  target="$package/$product"
  ditto --noextattr --norsrc "$products/$product" "$target"
  cp "$package/LICENSE" "$package/SDWebImage-LICENSE" "$target/Contents/Resources/"
  cp docs/brand-assets.md "$target/Contents/Resources/Service-credits.md"
  if [[ "$product" == MusaicFMPreferences.app ]]; then
    codesign "${sign_args[@]}" --entitlements MusaicFMPreferences/MusaicFMPreferences.entitlements "$target"
  else
    codesign "${sign_args[@]}" "$target"
  fi
  codesign --verify --strict "$target"
done
ditto -c -k --keepParent --norsrc "$package" "$staging/package.zip"
mv "$staging/package.zip" build/MusaicFM-macOS27.zip
printf '\nBuilt signed macOS 27 archive: %s/build/MusaicFM-macOS27.zip\n' "$PWD"
