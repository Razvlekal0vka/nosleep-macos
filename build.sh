#!/bin/bash
# Собирает NoSleep.app рядом с этим скриптом. / Build NoSleep.app beside this script
set -euo pipefail
cd "$(dirname "$0")"
A=NoSleep.app
rm -rf "$A"
mkdir -p "$A/Contents/MacOS"
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.nosleep</string>
<key>CFBundleName</key><string>Не спать</string>
<key>CFBundleDisplayName</key><string>Не спать</string>
<key>CFBundleExecutable</key><string>NoSleep</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 main.swift -o "$A/Contents/MacOS/NoSleep"
codesign --force --sign - "$A"
