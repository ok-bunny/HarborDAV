#!/bin/bash
# Build the Apache core as HarborDAV's own executable. The same SDK's public APR
# and PCRE2 libraries and the host's Apache modules provide the runtime services.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: build-httpd.sh OUTPUT_EXECUTABLE" >&2
    exit 2
fi
output=$1
case "$output" in /*) ;; *) output="$PWD/$output" ;; esac
vendor="$(cd "$(dirname "$0")/../Vendor" && pwd)"
integration="$(cd "$(dirname "$0")/Apache" && pwd)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/HarborHTTPD.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

cd "$vendor"
printf '%s  %s\n' \
    2eb102c7b7638033ab6ffaf5a2e7ec25e64e85776c82825c8273327344178395 \
    httpd-2.4.71-harbordav.tar.bz2 | shasum -a 256 -c --status
printf '%s  %s\n' \
    058462dc030e845ee627e19ac36347f561f5cc44d89eaf1c0010f2b363ab68d5 \
    pcre2.h | shasum -a 256 -c --status
tar -xjf httpd-2.4.71-harbordav.tar.bz2 -C "$stage"
cd "$stage/httpd-2.4.71"
patch -s -p1 < "$integration/listings.patch"
flags=(-isysroot "$sdk" -mmacosx-version-min=13.0 -O2 -Iinclude -Ios/unix -Iserver
       -Imodules/core -Imodules/http -I"$integration" -I"$stage" -I"$vendor"
       -I"$sdk/usr/include/apache2" -I"$sdk/usr/include/apr-1")
xcrun clang "${flags[@]}" server/gen_test_char.c -o "$stage/gen_test_char"
"$stage/gen_test_char" > "$stage/test_char.h"
printf 'so http autoindex' | awk -f build/build-modules-c.awk > "$stage/modules.c"
# Upstream's main() references this link anchor from generated exports.c.
# The dependent APR symbols come from dynamic libraries on this platform.
printf 'const void *ap_ugly_hack = 0;\n' >> "$stage/modules.c"

# These are the upstream core translation units from server/Makefile.in. On
# Darwin -export_dynamic retains symbols for the loadable modules. No generated
# exports.c or libtool wrapper is required.
core=(buildmark config log main vhost util util_fcgi util_script util_md5 util_cfgtree util_ebcdic util_time
      connection listen util_mutex mpm_common mpm_unix mpm_fdqueue util_charset util_cookies
      util_debug util_xml util_filter util_pcre util_regex scoreboard error_bucket protocol
      core request ssl provider eoc_bucket eor_bucket core_filters util_expr_parse util_expr_scan util_expr_eval)
sources=(os/unix/unixd.c modules/core/mod_so.c modules/generators/mod_autoindex.c "$stage/modules.c")
for name in "${core[@]}"; do sources+=("server/$name.c"); done
for name in http_core http_protocol http_request http_filters chunk_filter byterange_filter http_etag; do
    sources+=("modules/http/$name.c")
done
xcrun clang "${flags[@]}" "${sources[@]}" -Wl,-export_dynamic \
    -lapr-1 -laprutil-1 -lpcre2-8.0 -o "$stage/HarborHTTPD"
install -m 755 "$stage/HarborHTTPD" "$output"
