#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/RegionTest.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx13.0 \
  "$ROOT/tests/RegionTestApp.swift" -o "$APP/Contents/MacOS/RegionTest" \
  -framework SwiftUI -framework WebKit
cp "$ROOT/tests/index.html" "$APP/Contents/Resources/index.html"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RegionTest</string>
<key>CFBundleIdentifier</key><string>local.dolos.region-test</string>
<key>CFBundleExecutable</key><string>RegionTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
printf 'Region test app: %s\n' "$APP"
