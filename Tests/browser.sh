#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/HarborDAVBrowser.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT
helper="${HARBORDAV_BUILT_APP:-build/HarborDAV.app}/Contents/Helpers/HarborHTTPD"
if [ -x "$helper" ]; then
    cp "$helper" "$build_dir/HarborHTTPD"
else
    /bin/bash Tools/build-httpd.sh "$build_dir/HarborHTTPD"
fi
xcrun swiftc -module-cache-path "$build_dir/modules" \
    Sources/DAVService.swift Sources/Identity.swift Sources/ShareStore.swift \
    Tests/Loopback.swift Tests/BrowserUploads.swift Tests/browser.swift -o "$build_dir/browser"
"$build_dir/browser" Resources/browser.js
