#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
profile=${MUSAICFM_NOTARY_PROFILE:-MusaicFM}
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
archive=build/MusaicFM-macOS27.zip
ditto -x -k "$archive" "$staging"
package="$staging/MusaicFM-macOS27"
app="$package/MusaicFMPreferences.app"
saver="$package/MusaicFM.saver"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$version" == "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$saver/Contents/Info.plist")" ]]
for bundle in "$app" "$saver"; do
  cmp LICENSE "$bundle/Contents/Resources/LICENSE"
  codesign --verify --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$bundle"
done
xcrun notarytool submit "$archive" --keychain-profile "$profile" --wait --output-format plist > "$staging/result.plist"
status=$(/usr/libexec/PlistBuddy -c 'Print status' "$staging/result.plist")
request=$(/usr/libexec/PlistBuddy -c 'Print id' "$staging/result.plist")
if [[ "$status" != Accepted ]]; then
  echo "Notarisation $status. Request $request" >&2
  xcrun notarytool log "$request" --keychain-profile "$profile" >&2
  exit 1
fi
# Gatekeeper can retrieve the saver ticket online. Staple the companion's ticket as well.
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"
codesign --verify --strict -R '=notarized' "$saver"
asset="MusaicFM-$version-macOS27.zip"
ditto -c -k --keepParent "$package" "$staging/$asset"
checksum=$(shasum -a 256 "$staging/$asset" | cut -d' ' -f1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$checksum/g" packaging/musaicfm-modern.rb.in > "$staging/musaicfm-modern.rb"
mkdir -p build/distribution
mv "$staging/$asset" "$staging/musaicfm-modern.rb" build/distribution/
printf 'Notarised %s (request %s)\nSHA-256 %s\n' "$asset" "$request" "$checksum"
