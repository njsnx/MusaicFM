#!/bin/bash
set -euo pipefail

# Compile an Objective-C fixture entry point, then let the Swift driver link the
# current helper objects. This retains Swift runtime/autolink dependencies when
# the production helper contains SwiftUI and a local Swift package.
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source=${1:?Pass the Objective-C fixture source}
link_list=${2:?Pass the helper LinkFileList}
executable=${3:?Pass the fixture executable path}
output_root=${4:?Pass the fixture object directory}
products="$repo_root/build/DerivedData/Build/Products/Debug"
mkdir -p "$output_root"

python3 - "$link_list" "$output_root/TestObjects.LinkFileList" "$products" <<'PY'
from pathlib import Path
import shlex
import sys

source, target, products = map(Path, sys.argv[1:])
lines = []
objects = set()
for line in source.read_text().splitlines():
    if not line.strip():
        continue
    values = shlex.split(line)
    if len(values) != 1:
        raise SystemExit(f"Invalid object path in {source}")
    path = Path(values[0])
    if path.name == "main.o":
        continue
    objects.add(path.resolve())
    lines.append(line)

# Xcode can place a Swift package's static product outside the app LinkFileList.
# Include that product once, while avoiding a duplicate if Xcode put it inside.
for candidate in (products / "MusaicCore.o", products / "libMusaicCore.a"):
    if candidate.is_file():
        if candidate.resolve() not in objects:
            lines.append('"' + str(candidate) + '"')
        break
target.write_text("\n".join(lines) + "\n")
PY

sdk="$(xcrun --sdk macosx --show-sdk-path)"
object="$output_root/NativeHarnessMain.o"
xcrun clang -fobjc-arc -fmodules -mmacosx-version-min=27.0 -isysroot "$sdk" \
    -c "$source" -o "$object"
xcrun swiftc -target arm64-apple-macosx27.0 -sdk "$sdk" \
    -framework AppKit -framework ScreenSaver -framework QuartzCore \
    -framework CoreImage -framework WebKit -framework Security \
    -framework AuthenticationServices -framework LocalAuthentication \
    -framework ScriptingBridge -framework ImageIO -framework UniformTypeIdentifiers \
    "$object" -Xlinker -filelist -Xlinker "$output_root/TestObjects.LinkFileList" \
    -o "$executable"
