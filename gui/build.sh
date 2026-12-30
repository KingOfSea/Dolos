#!/bin/bash
set -euo pipefail
GUI_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$GUI_DIR/.." && pwd)"
BUILD_DIR="$GUI_DIR/build"
APP_DIR="$PROJECT_DIR/dist/Dolos.app"
ENGINE_DIR="$APP_DIR/Contents/Resources/Engine"
mkdir -p "$BUILD_DIR" "$APP_DIR/Contents/MacOS" "$ENGINE_DIR"
make -C "$PROJECT_DIR" all
mkdir -p "$APP_DIR/Contents/Resources/RegionArt"
cp "$GUI_DIR"/RegionArt/*.jpg "$APP_DIR/Contents/Resources/RegionArt/"
python3 "$GUI_DIR/generate_attach.py" "$PROJECT_DIR/spoof.c" "$BUILD_DIR/attach_engine.c"
xcrun clang -I"$PROJECT_DIR" -O2 -Wall -Wextra -arch arm64 -arch arm64e -fPIC -dynamiclib \
  "$BUILD_DIR/attach_engine.c" "$BUILD_DIR/attach_objc.m" -o "$ENGINE_DIR/libspoof-attach.dylib" \
  -framework IOKit -framework CoreFoundation -framework Foundation -framework CoreWLAN -framework StoreKit $(make -s -C "$PROJECT_DIR" print-objc-undefined)
cp "$PROJECT_DIR/spoofwrap" "$PROJECT_DIR/libspoof.dylib" "$PROJECT_DIR/probe" "$PROJECT_DIR/region_probe" "$ENGINE_DIR/"
cp "$GUI_DIR/attach.js" "$GUI_DIR/attach_driver.py" "$GUI_DIR/frida_install.py" "$BUILD_DIR/attach_engine.json" "$ENGINE_DIR/"

# ---- 图标 ----
ICON_SRC="$GUI_DIR/dolos.png"
ICONSET="$BUILD_DIR/dolos.iconset"
if [ -f "$ICON_SRC" ]; then
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  sips -z 16 16 "$ICON_SRC" --out "$ICONSET/icon_16x16.png" >/dev/null
  sips -z 32 32 "$ICON_SRC" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
  sips -z 32 32 "$ICON_SRC" --out "$ICONSET/icon_32x32.png" >/dev/null
  sips -z 64 64 "$ICON_SRC" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
  sips -z 128 128 "$ICON_SRC" --out "$ICONSET/icon_128x128.png" >/dev/null
  sips -z 256 256 "$ICON_SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
  sips -z 256 256 "$ICON_SRC" --out "$ICONSET/icon_256x256.png" >/dev/null
  sips -z 512 512 "$ICON_SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
  sips -z 512 512 "$ICON_SRC" --out "$ICONSET/icon_512x512.png" >/dev/null
  cp "$ICON_SRC" "$ICONSET/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/dolos.icns"
  rm -rf "$ICONSET"
fi

if [ -x "$GUI_DIR/.venv/bin/python3" ]; then
  printf '%s\n' "$GUI_DIR/.venv/bin/python3" > "$ENGINE_DIR/python-path.txt"
else
  command -v python3 > "$ENGINE_DIR/python-path.txt"
fi
# StoreKit needs an application bundle on macOS. Use the same read-only
# probe as the storefront tests so a missing CLI reading stays visible.
STORE_APP="$ENGINE_DIR/StorefrontProbe.app"
mkdir -p "$STORE_APP/Contents/MacOS"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macosx13.0 \
  "$PROJECT_DIR/tests/storefront_probe.swift" -framework StoreKit \
  -o "$STORE_APP/Contents/MacOS/StorefrontProbe"
cat > "$STORE_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.dolos.storefront-probe</string>
<key>CFBundleExecutable</key><string>StorefrontProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$STORE_APP"

xcrun swiftc -swift-version 5 -import-objc-header "$GUI_DIR/../region_locale.h" -O -target arm64-apple-macosx13.0 \
  "$GUI_DIR/Model.swift" "$GUI_DIR/FridaEnvironment.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/TerminalMain.swift" \
  -o "$ENGINE_DIR/dolos-run"
xcrun swiftc -swift-version 5 -import-objc-header "$GUI_DIR/../region_locale.h" -O -target arm64-apple-macosx13.0 \
  "$GUI_DIR/Model.swift" "$GUI_DIR/CallLog.swift" "$GUI_DIR/FridaEnvironment.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/Controller.swift" "$GUI_DIR/App.swift" "$GUI_DIR/ProcessCards.swift" "$GUI_DIR/RegionDiagnostics.swift" "$GUI_DIR/RegionView.swift" "$GUI_DIR/SecurityView.swift" \
  -o "$APP_DIR/Contents/MacOS/DolosApp" \
  -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Dolos</string>
<key>CFBundleDisplayName</key><string>Dolos</string>
<key>CFBundleIdentifier</key><string>local.dolos.app</string>
<key>CFBundleExecutable</key><string>DolosApp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.3.3</string>
<key>CFBundleVersion</key><string>22</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleIconFile</key><string>dolos.icns</string>
</dict></plist>
PLIST
codesign --force --sign - "$ENGINE_DIR/libspoof-attach.dylib"
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
printf '\n应用已生成：%s\n' "$APP_DIR"
