#!/bin/bash
# Builds Tandem.app (ad-hoc signed) into dist/ and installs it to ~/Applications.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
VERSION="$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.0.0)"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"

cd "$ROOT/mac"
BIN="$(SDKROOT="$SDK" swift build -c release --show-bin-path)/Tandem"
rm -f "$BIN"   # never package a stale binary
LOG="$(mktemp)"
if ! SDKROOT="$SDK" swift build -c release --product Tandem >"$LOG" 2>&1; then
  grep -E "error" "$LOG" | head -20; echo "build failed (full log: $LOG)"; exit 1
fi
grep -E "Build complete" "$LOG" || true
[ -x "$BIN" ] || { echo "build produced no binary"; exit 1; }

APP="$ROOT/dist/Tandem.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tandem"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Bundle the phone app so the pairing screen can offer it over Wi-Fi.
[ -f "$ROOT/dist/Tandem.apk" ] && cp "$ROOT/dist/Tandem.apk" "$APP/Contents/Resources/Tandem.apk" || echo "note: dist/Tandem.apk missing, run make android first to bundle it"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.tandem.mac</string>
  <key>CFBundleName</key><string>Tandem</string>
  <key>CFBundleDisplayName</key><string>Tandem</string>
  <key>CFBundleExecutable</key><string>Tandem</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSLocalNetworkUsageDescription</key><string>Tandem talks to your phone directly over your Wi-Fi.</string>
  <key>NSBonjourServices</key><array><string>_tandem._tcp</string></array>
  <key>NSUserNotificationAlertStyle</key><string>alert</string>
</dict>
</plist>
EOF
codesign --force --deep --sign - --identifier io.tandem.mac "$APP" >/dev/null 2>&1
codesign --verify "$APP" && echo "signed (ad-hoc): $APP"

if [ "${NO_INSTALL:-0}" != "1" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Tandem.app"
  cp -R "$APP" "$HOME/Applications/Tandem.app"
  echo "installed: ~/Applications/Tandem.app"
fi
