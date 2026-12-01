#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != --resume ) ]]; then
  echo "Usage: $0 [--resume]" >&2
  exit 2
fi
repo=njsnx/MusaicFM
tap=njsnx/homebrew-tap
version=$(awk '/MARKETING_VERSION =/ {gsub(/;/, "", $3); print $3}' MusaicFM.xcodeproj/project.pbxproj | sort -u)
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Both targets must declare the same release version.' >&2
  exit 1
fi
tag="v$version"
asset="MusaicFM-$version-macOS27.zip"
out=build/distribution
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
gh auth status --active --hostname github.com
revision=$(git rev-parse HEAD)
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
  echo 'Use a clean release checkout so the release tag matches the binaries.' >&2
  exit 1
fi
gh api "repos/$repo/commits/$revision" --silent
# Reuse the published bytes on a retry so the cask always pins the downloadable ZIP.
publish=false
if gh release view "$tag" --repo "$repo" --json isDraft > "$scratch/existing.json" 2>/dev/null; then
  if [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" != "$revision" ]]; then
    echo "Release $tag already belongs to a different commit. Use its tagged checkout to verify that release, or increment the version before publishing new work." >&2
    exit 1
  fi
  [[ "$(/usr/bin/plutil -extract isDraft raw "$scratch/existing.json")" == false ]]
  gh release download "$tag" --repo "$repo" -p "$asset" --dir "$scratch"
else
  if [[ "${1:-}" != --resume ]]; then
    if [[ -z "${MUSAICFM_SIGN_IDENTITY:-}" ]]; then
      identities=$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')
      if [[ ! "$identities" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo 'Select a Developer ID Application identity with MUSAICFM_SIGN_IDENTITY.' >&2
        exit 1
      fi
      export MUSAICFM_SIGN_IDENTITY="$identities"
    fi
    xcrun notarytool history --keychain-profile "${MUSAICFM_NOTARY_PROFILE:-MusaicFM}" >/dev/null
    bash scripts/build.sh Release
  fi
  bash scripts/notarize.sh "${1:-}"
  cp "$out/$asset" "$scratch/$asset"
  publish=true
fi
ditto -x -k "$scratch/$asset" "$scratch/extracted"
package="$scratch/extracted/MusaicFM-macOS27"
for bundle in "$package/MusaicFM.saver" "$package/MusaicFMPreferences.app"; do
  [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$bundle/Contents/Info.plist")" == "$version" ]]
  codesign --verify --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$bundle"
  cmp LICENSE "$bundle/Contents/Resources/LICENSE"
done
xcrun stapler validate "$package/MusaicFMPreferences.app"
if [[ "$publish" != true ]]; then
  codesign --verify --check-notarization "$package/MusaicFM.saver"
fi
if [[ "$publish" == true ]]; then
  gh release create "$tag" "$scratch/$asset" --repo "$repo" --target "$revision" \
    --title "MusaicFM $version" --notes-file packaging/release-notes.md
fi
sha=$(shasum -a 256 "$scratch/$asset" | cut -d' ' -f1)
file=Casks/musaicfm-modern.rb
mkdir -p "$out"
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" packaging/musaicfm-modern.rb.in > "$out/musaicfm-modern.rb"
if ! gh repo view "$tap" --json name >/dev/null 2>&1; then
  gh repo create "$tap" --public --add-readme --description 'Homebrew casks maintained by njsnx'
fi
old_sha=$(gh api "repos/$tap/contents/$file" --jq .sha 2>/dev/null || true)
if [[ "$old_sha" != "$(git hash-object "$out/musaicfm-modern.rb")" ]]; then
  args=()
  if [[ -n "$old_sha" ]]; then args+=(-f "sha=$old_sha"); fi
  gh api --method PUT "repos/$tap/contents/$file" -f "message=Publish MusaicFM $version" \
    -f "content=$(base64 < "$out/musaicfm-modern.rb" | tr -d '\n')" \
    ${args[@]+"${args[@]}"} --silent
fi
[[ "$(gh api "repos/$tap/contents/$file" --jq .sha)" == "$(git hash-object "$out/musaicfm-modern.rb")" ]]
echo "https://github.com/$repo/releases/tag/$tag"
echo 'brew install --cask njsnx/tap/musaicfm-modern'
