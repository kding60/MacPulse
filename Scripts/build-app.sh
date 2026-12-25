#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacPulse"
BUILD_DIR="$ROOT_DIR/.build/release"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"

echo "Building $APP_NAME and macpulse-smc (release)..."
cd "$ROOT_DIR"
swift build -c release

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/MacPulse" "$APP_BUNDLE/Contents/MacOS/MacPulse"
cp "$BUILD_DIR/macpulse-smc" "$APP_BUNDLE/Contents/Resources/macpulse-smc"
cp "$ROOT_DIR/Scripts/install-helper.sh" "$APP_BUNDLE/Contents/Resources/install-helper.sh"
if [[ -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/MacPulse" "$APP_BUNDLE/Contents/Resources/macpulse-smc" "$APP_BUNDLE/Contents/Resources/install-helper.sh"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MacPulse</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.MacPulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacPulse</string>
    <key>CFBundleDisplayName</key>
    <string>MacPulse</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>MacPulse reads connected Bluetooth devices to display them in your system overview.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Sign with persistent local dev cert if available (preserves macOS TCC permissions across rebuilds),
# otherwise fall back to ad-hoc signing.
SIGN_ID="-"
if security find-identity -p codesigning 2>/dev/null | grep -q '"MacPulse Local Dev"'; then
    SIGN_ID="MacPulse Local Dev"
fi
echo "Signing with identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"

echo "Packaged: $APP_BUNDLE"
