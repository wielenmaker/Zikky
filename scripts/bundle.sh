#!/bin/sh
# Builds dist/P0.app and dist/P0-<version>.zip (ad-hoc signed).
# Usage: scripts/bundle.sh [version]
set -eu
cd "$(dirname "$0")/.."
version=${1:-0.0.1}
app=dist/P0.app

zig build -Doptimize=ReleaseFast
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp zig-out/bin/p0 "$app/Contents/MacOS/"
cp assets/P0.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>p0</string>
	<key>CFBundleIdentifier</key><string>dev.p0.editor</string>
	<key>CFBundleName</key><string>P0</string>
	<key>CFBundleDisplayName</key><string>P0</string>
	<key>CFBundleIconFile</key><string>P0</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" "dist/P0-$version.zip"
