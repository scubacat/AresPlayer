#!/bin/bash
set -eu
cd "$(dirname "$0")"
prefix="$(brew --prefix)"
app=.build/AresPlayer.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp Ares.icns "$app/Resources/"
swiftc -target arm64-apple-macosx27.0 -parse-as-library -O -module-cache-path "$PWD/.build/cache" -I "$prefix/include" -L "$prefix/lib" -lmpv -import-objc-header engine.h PlaybackHistory.swift GPU.swift Video.swift Player.swift -o "$app/MacOS/AresPlayer"
cat > "$app/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>Ares.icns</string>
<key>CFBundleExecutable</key><string>AresPlayer</string>
<key>CFBundleIdentifier</key><string>local.ares.player</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>AresPlayer</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force -s - .build/AresPlayer.app
