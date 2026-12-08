#!/bin/zsh
# Builds HighlightAnything.app into ./build and signs it.
#
# A stable signing identity matters: macOS ties the Accessibility grant to the
# app's signature, so an unsigned or ad-hoc build loses the grant on every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

# The tests and SwiftUI need full Xcode, not just the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c release --product HighlightAnything
swift build -c release --product hl

APP=build/HighlightAnything.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/HighlightAnything "$APP/Contents/MacOS/HighlightAnything"
# A fresh file: copying over a binary that is running (the MCP server) keeps its old
# signature cached, and macOS kills the new one on launch.
rm -f build/hl
cp .build/release/hl build/hl

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>app.highlightanything.HighlightAnything</string>
  <key>CFBundleName</key><string>Highlight Anything</string>
  <key>CFBundleDisplayName</key><string>Highlight Anything</string>
  <key>CFBundleExecutable</key><string>HighlightAnything</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Highlight Anything asks your browser for the address of the page you highlighted on.</string>
</dict>
</plist>
PLIST

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk 'NR==1 && /\)/ {print $2}')}"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" "$APP"
  echo "Signed with identity $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "No signing identity found; signed ad hoc. Accessibility must be re-granted after each rebuild."
fi
echo "Built $APP"
