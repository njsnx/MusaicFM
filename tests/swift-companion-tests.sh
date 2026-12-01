#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
output="$repo_root/build/swift-companion-tests"
products="$repo_root/build/DerivedData/Build/Products/Debug"
helper="$products/MusaicFMPreferences.app"
link_list="$repo_root/build/DerivedData/Build/Intermediates.noindex/MusaicFM.build/Debug/MusaicFMPreferences.build/Objects-normal/arm64/MusaicFMPreferences.LinkFileList"
evidence="${1:-$output/evidence}"
mkdir -p "$output" "$evidence"
settings="$(mktemp -d "$output/settings.XXXXXX")"
chmod 700 "$settings"
trap 'rm -rf "$settings"' EXIT
test_app="$output/SwiftCompanionTests.app"
ditto "$helper" "$test_app"

python3 - "$link_list" "$output/TestObjects.LinkFileList" "$products" "$repo_root" <<'PY'
from pathlib import Path
import shlex
import sys
source, target, products, root = map(Path, sys.argv[1:])
swift_names = {path.stem + '.o' for path in (root / 'MusaicFMPreferences/Swift').glob('*.swift')}
swift_names.add('main.o')
lines, objects = [], set()
for line in source.read_text().splitlines():
    if not line.strip():
        continue
    values = shlex.split(line)
    if len(values) != 1:
        raise SystemExit('Invalid helper object path')
    path = Path(values[0])
    if path.name in swift_names:
        continue
    objects.add(path.resolve())
    lines.append(line)
for product in (products / 'MusaicCore.o', products / 'libMusaicCore.a'):
    if product.is_file():
        if product.resolve() not in objects:
            lines.append('"' + str(product) + '"')
        break
else:
    raise SystemExit('Build the Debug helper and its MusaicCore package before running this suite')
target.write_text('\n'.join(lines) + '\n')
PY

cat > "$output/TestBridge.h" <<HEADER
#import "$repo_root/MusaicFMPreferences/Swift/MusaicFMPreferences-Bridging-Header.h"
#import "$repo_root/MusaicFM/AppleMusicArtworkStore.h"
HEADER
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -swift-version 6 -DDEBUG -parse-as-library \
    -target arm64-apple-macosx27.0 -sdk "$sdk" -I "$products" \
    -import-objc-header "$output/TestBridge.h" \
    -framework AppKit -framework SwiftUI -framework ScreenSaver -framework QuartzCore \
    -framework CoreImage -framework WebKit -framework Security -framework AuthenticationServices \
    -framework LocalAuthentication -framework ScriptingBridge -framework ImageIO \
    -framework UniformTypeIdentifiers \
    MusaicFMPreferences/Swift/*.swift tests/swift-companion-tests.swift \
    -Xlinker -filelist -Xlinker "$output/TestObjects.LinkFileList" \
    -o "$test_app/Contents/MacOS/MusaicFMPreferences"
MUSAICFM_SETTINGS_ROOT="$settings" "$test_app/Contents/MacOS/MusaicFMPreferences" "$settings" "$evidence" \
    2>&1 | tee "$evidence/results.txt"
