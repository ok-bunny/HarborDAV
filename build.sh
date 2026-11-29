#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/harbordav-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="${1:-build}/HarborDAV.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
/bin/bash Tools/build-httpd.sh "$scratch/HarborHTTPD"
cp "$scratch/HarborHTTPD" "$app/Contents/Helpers/"
codesign --force --sign - --identifier local.harbordav.Server.httpd "$app/Contents/Helpers/HarborHTTPD"
arch=$(uname -m)
xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" -module-cache-path "$scratch/modules" Sources/*.swift -o "$scratch/HarborDAV"
xcrun swiftc -module-cache-path "$scratch/modules" Tools/icon.swift -o "$scratch/icon"
"$scratch/icon" "$scratch/AppIcon.icns"
cp Info.plist "$app/Contents/"
cp "$scratch/HarborDAV" "$app/Contents/MacOS/"
cp "$scratch/AppIcon.icns" Resources/browser.js "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/licenses"
cp Vendor/LICENSE-* Vendor/NOTICE-* "$app/Contents/Resources/licenses/"
codesign --force --sign - --identifier local.harbordav.Server "$app"
codesign --verify --deep --strict "$app"
echo "构建完成 $app"
