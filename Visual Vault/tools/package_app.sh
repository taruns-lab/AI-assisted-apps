#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release --product VisualVault

APP="$ROOT/dist/Visual Vault.app"
CONTENTS="$APP/Contents"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT/.build/release/VisualVault" "$CONTENTS/MacOS/VisualVault"
cp "$ROOT/Sources/VisualVaultApp/Resources/index.html" "$CONTENTS/Resources/index.html"
cp "$ROOT/Sources/VisualVaultApp/Resources/app.js" "$CONTENTS/Resources/app.js"
cp "$ROOT/Sources/VisualVaultApp/Resources/styles.css" "$CONTENTS/Resources/styles.css"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>Visual Vault</string>
  <key>CFBundleExecutable</key><string>VisualVault</string>
  <key>CFBundleIdentifier</key><string>com.visualvault.app</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Visual Vault</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
mkdir -p "$ROOT/dist"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ROOT/dist/Visual Vault macOS.zip"
echo "Built $APP"
echo "Built $ROOT/dist/Visual Vault macOS.zip"
