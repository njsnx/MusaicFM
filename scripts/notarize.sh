#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
profile=${MUSAICFM_NOTARY_PROFILE:-MusaicFM}
backend=${MUSAICFM_NOTARY_BACKEND:-notarytool}
case "$backend" in
  notarytool) ;;
  asc)
    if [[ "${1:-}" != --resume ]]; then
      echo 'The asc backend resumes accepted submissions. Submit the signed ZIP with asc notarization submit --file build/MusaicFM-macOS27.zip --wait, then rerun with --resume.' >&2
      exit 2
    fi
    command -v asc >/dev/null
    ;;
  *)
    echo 'MUSAICFM_NOTARY_BACKEND must be notarytool or asc.' >&2
    exit 2
    ;;
esac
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
# Match Apple's ticket to both signed executables and the exact ZIP submitted.
saver_hash=$(codesign -dvvv "$saver" 2>&1 | sed -n 's/^CDHash=//p')
app_hash=$(codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p')
zip_hash=$(shasum -a 256 "$archive" | cut -d' ' -f1)
auth=(--keychain-profile "$profile")
if [[ "${1:-}" == --resume ]]; then
  if [[ "$backend" == asc ]]; then
    asc notarization list --output json > "$staging/history.json"
  else
    xcrun notarytool history "${auth[@]}" -f json > "$staging/history.json"
  fi
  python3 - "$staging/history.json" "${archive##*/}" "$backend" > "$staging/ids" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as stream:
    result = json.load(stream)
items = result["history"] if sys.argv[3] == "notarytool" else [
    dict(item["attributes"], id=item["id"]) for item in result["data"]
]
for item in items:
    if item["status"] == "Accepted" and item["name"] == sys.argv[2]:
        print(item["id"])
PYTHON
else
  xcrun notarytool submit "$archive" "${auth[@]}" --wait -f plist > "$staging/result.plist"
  request=$(/usr/libexec/PlistBuddy -c 'Print id' "$staging/result.plist")
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print status' "$staging/result.plist")" != Accepted ]]; then
    xcrun notarytool log "$request" "${auth[@]}" >&2
    exit 1
  fi
  printf '%s\n' "$request" > "$staging/ids"
fi
matched=false
while IFS= read -r request; do
  if [[ "$backend" == asc ]]; then
    python3 - "$request" "$staging/log.json" <<'PYTHON'
import json, pathlib, subprocess, sys, urllib.request
response = json.loads(subprocess.check_output([
    "asc", "notarization", "log", "--id", sys.argv[1], "--output", "json"
], text=True))
url = response["data"]["attributes"]["developerLogUrl"]
with urllib.request.urlopen(url, timeout=60) as stream:
    log = json.load(stream)
pathlib.Path(sys.argv[2]).write_text(json.dumps(log) + "\n")
PYTHON
  else
    xcrun notarytool log "$request" "$staging/log.json" "${auth[@]}"
  fi
  if python3 - "$staging/log.json" "$zip_hash" "$app_hash" "$saver_hash" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as stream:
    log = json.load(stream)
if log["status"] != "Accepted" or log["sha256"].lower() != sys.argv[2]:
    sys.exit(1)
hashes = {entry["cdhash"].lower() for entry in log["ticketContents"]}
missing = set(sys.argv[3:]) - hashes
if missing:
    sys.exit("Apple's ticket is missing bundle CDHash: " + ", ".join(missing))
PYTHON
  then
    matched=true
    break
  fi
done < "$staging/ids"
if [[ "$matched" != true ]]; then
  echo "No accepted Apple ticket covers this ZIP ($zip_hash) and both bundle hashes." >&2
  exit 1
fi
printf 'Apple ticket %s covers the archive, app and screensaver.\n' "$request"
# Gatekeeper can retrieve the saver ticket online. Staple the companion's ticket as well.
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"
codesign --verify --strict "$saver"
asset="MusaicFM-$version-macOS27.zip"
ditto -c -k --keepParent "$package" "$staging/$asset"
checksum=$(shasum -a 256 "$staging/$asset" | cut -d' ' -f1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$checksum/g" packaging/musaicfm-modern.rb.in > "$staging/musaicfm-modern.rb"
mkdir -p build/distribution
mv "$staging/$asset" "$staging/musaicfm-modern.rb" build/distribution/
printf 'Notarised %s (request %s)\nSHA-256 %s\n' "$asset" "$request" "$checksum"
