#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Nextline
binary=$(swift build -c release --show-bin-path)
bundle=dist/Nextline.app
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$binary/Nextline" "$bundle/Contents/MacOS/Nextline"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
swift Scripts/Icon.swift .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$bundle/Contents/Resources/AppIcon.icns"
ditto "$binary/GRDB_GRDB.bundle" "$bundle/Contents/Resources/GRDB_GRDB.bundle"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
printf '%s\n' "$PWD/$bundle"
