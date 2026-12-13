#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DEST="$HOME/Applications/PiTask.app"
CLI_DEST="$HOME/.local/bin/pitask"

if [[ "${1:-}" == "--system" ]]; then
  APP_DEST="/Applications/PiTask.app"
fi

echo "==> Building PiTask (release)..."
cd "$ROOT_DIR"
SWIFT_BUILD_FLAGS=()
if [[ "${PITASK_SANDBOX_MODE:-}" == "interactive" || "${PITASK_SANDBOX_MODE:-}" == "restricted" ]]; then
  SWIFT_BUILD_FLAGS+=(--disable-sandbox)
fi
swift build -c release "${SWIFT_BUILD_FLAGS[@]}"

BIN_DIR="$(swift build -c release "${SWIFT_BUILD_FLAGS[@]}" --show-bin-path)"
echo "==> Installing CLI -> $CLI_DEST"
mkdir -p "$(dirname "$CLI_DEST")"
cp -f "$BIN_DIR/pitask" "$CLI_DEST"
chmod +x "$CLI_DEST"

echo "==> Packaging PiTask.app -> $APP_DEST"
rm -rf "$APP_DEST"
mkdir -p "$APP_DEST/Contents/MacOS" "$APP_DEST/Contents/Resources"
cp -f "$BIN_DIR/PiTaskApp" "$APP_DEST/Contents/MacOS/PiTaskApp"
chmod +x "$APP_DEST/Contents/MacOS/PiTaskApp"

# Copy SwiftPM resource bundles & pi-extensions
if [[ -d "$BIN_DIR/PiTask_PiTaskApp.bundle" ]]; then
  cp -R "$BIN_DIR/PiTask_PiTaskApp.bundle" "$APP_DEST/Contents/Resources/"
fi
if [[ -d "$BIN_DIR/PiTask_PiTaskDesignSystem.bundle" ]]; then
  cp -R "$BIN_DIR/PiTask_PiTaskDesignSystem.bundle" "$APP_DEST/Contents/Resources/"
fi
if [[ -d "$ROOT_DIR/Sources/PiTaskApp/Resources/pi-extensions" ]]; then
  cp -R "$ROOT_DIR/Sources/PiTaskApp/Resources/pi-extensions" "$APP_DEST/Contents/Resources/"
fi
if [[ -f "$ROOT_DIR/Resources/AppIcon/AppIcon.icns" ]]; then
  cp -f "$ROOT_DIR/Resources/AppIcon/AppIcon.icns" "$APP_DEST/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DEST/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh-Hans</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>zh-Hans</string>
    <string>en</string>
  </array>
  <key>CFBundleExecutable</key>
  <string>PiTaskApp</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>org.pitask.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>PiTask</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>org.pitask.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>pitask</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "==> Done! CLI: $CLI_DEST | App: $APP_DEST"
