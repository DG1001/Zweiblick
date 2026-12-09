#!/bin/bash
# Baut MacCommander.app (benötigt Xcode oder die Command Line Tools)
set -e
cd "$(dirname "$0")"
swift build -c release
APP=MacCommander.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/MacCommander "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>MacCommander</string>
<key>CFBundleIdentifier</key><string>local.maccommander</string>
<key>CFBundleExecutable</key><string>MacCommander</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null || true
echo "Fertig: $PWD/$APP"
