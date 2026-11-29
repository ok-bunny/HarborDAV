#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/HarborDAVSmoke.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT
helper="${HARBORDAV_BUILT_APP:-build/HarborDAV.app}/Contents/Helpers/HarborHTTPD"
if [ -x "$helper" ]; then
    cp "$helper" "$build_dir/HarborHTTPD"
else
    /bin/bash Tools/build-httpd.sh "$build_dir/HarborHTTPD"
fi
xcrun swiftc -module-cache-path "$build_dir/modules" \
    Sources/DAVService.swift Sources/Identity.swift Sources/ShareStore.swift \
    Tests/Loopback.swift Tests/smoke.swift -o "$build_dir/smoke"
"$build_dir/smoke" Resources/browser.js
