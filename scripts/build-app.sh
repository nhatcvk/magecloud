#!/usr/bin/env bash
# Builds build/MageCloud.app from the Swift package. No third-party dependencies.
# VERSION=1.2.0 sets the version shown in the app (default 0.1.0); BUILD sets the build number (default 1).
# UNIVERSAL=1 builds for Apple silicon and Intel in one app; that needs the full Xcode, not just the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-1}"
ARCHS=()
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/MageCloud"
APP="build/MageCloud.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MageCloud"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate with scripts/make-icon.sh
# Package versions of the MariaDB MCP server that the Install button uses (the repository has no lock file of its own).
cp Resources/mariadb-mcp.uv.lock "$APP/Contents/Resources/mariadb-mcp.uv.lock"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MageCloud</string>
  <key>CFBundleDisplayName</key><string>MageCloud</string>
  <key>CFBundleIdentifier</key><string>io.github.nhatcvk.magecloud</string>
  <key>CFBundleExecutable</key><string>MageCloud</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>MageCloud asks iTerm or cmux to open an SSH or MySQL session.</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built: $APP"
