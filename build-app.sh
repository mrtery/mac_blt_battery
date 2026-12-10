#!/bin/zsh
# Builds a release BTBattery.app (menu bar only) into ./build.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/BTBattery.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/BTBattery "$APP/Contents/MacOS/BTBattery"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>BTBattery</string>
  <key>CFBundleDisplayName</key><string>블루투스 배터리</string>
  <key>CFBundleIdentifier</key><string>local.btbattery</string>
  <key>CFBundleExecutable</key><string>BTBattery</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
# A stable identity keeps macOS permissions across rebuilds; ad-hoc signing changes every build.
# Hardened runtime blocks DYLD_INSERT_LIBRARIES, so other code cannot borrow the app's Input Monitoring grant.
SIGN_ID="BTBattery Local Signing"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
  codesign --force --options runtime --sign "$SIGN_ID" "$APP"
else
  echo "warning: '$SIGN_ID' not found (run scripts/make-signing-cert.sh); using ad-hoc signing" >&2
  codesign --force --options runtime --sign - "$APP"
fi
echo "Built $APP"
