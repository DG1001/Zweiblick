#!/bin/bash
# Baut MacCommander.app (benötigt Xcode oder die Command Line Tools)
set -e
cd "$(dirname "$0")"
swift build -c release
APP=MacCommander.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/de.lproj"
cp .build/release/MacCommander "$APP/Contents/MacOS/"

# App-Symbol zeichnen (ohne Symbol startet die App trotzdem)
ICONSET="$(mktemp -d)/AppIcon.iconset"
if swift Tools/make-icon.swift "$ICONSET" && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then :
else echo "Hinweis: App-Symbol konnte nicht erzeugt werden"; fi
rm -rf "$(dirname "$ICONSET")"

cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>MacCommander</string>
<key>CFBundleDisplayName</key><string>MacCommander</string>
<key>CFBundleIdentifier</key><string>local.maccommander</string>
<key>CFBundleExecutable</key><string>MacCommander</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleDevelopmentRegion</key><string>de</string>
<key>CFBundleLocalizations</key><array><string>de</string></array>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null || true
echo "Fertig: $PWD/$APP"
