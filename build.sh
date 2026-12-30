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
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleDocumentTypes</key>
<array><dict>
    <key>CFBundleTypeName</key><string>Video</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key>
    <array>
        <string>public.mpeg-4</string>
        <string>org.matroska.mkv</string>
        <string>public.avi</string>
        <string>com.apple.quicktime-movie</string>
        <string>org.webmproject.webm</string>
        <string>com.apple.m4v-video</string>
        <string>com.adobe.flash.video</string>
        <string>public.mpeg</string>
        <string>public.mpeg-2-transport-stream</string>
    </array>
</dict></array>
<key>UTImportedTypeDeclarations</key>
<array><dict>
    <key>UTTypeIdentifier</key><string>org.matroska.mkv</string>
    <key>UTTypeDescription</key><string>Matroska Video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict>
        <key>public.filename-extension</key><array><string>mkv</string></array>
        <key>public.mime-type</key><string>video/x-matroska</string>
    </dict>
</dict></array>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Keep the signing identity local to the developer's environment.
identity="${ARES_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f .signing-identity ]]; then
    identity="$(cat .signing-identity)"
    [[ -n "$identity" ]] || { echo "Empty .signing-identity" >&2; exit 1; }
fi
identity="${identity:--}"
if [[ "$identity" == "-" ]]; then
    echo "AresPlayer: using ad hoc signing" >&2
fi
codesign --force --sign "$identity" .build/AresPlayer.app
codesign --verify --strict .build/AresPlayer.app
