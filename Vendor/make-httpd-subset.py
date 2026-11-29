#!/usr/bin/env python3
"""Recreate HarborDAV's unmodified Apache source subset from the upstream archive."""

import argparse
import hashlib
import io
import tarfile
from pathlib import Path

VERSION = "2.4.71"
PREFIX = f"httpd-{VERSION}/"
UPSTREAM_SHA512 = (
    "b0eca2692e7672226e9b80e21ad64d7eda48bd5f3a1b774e3719baaa8a38e618e"
    "0ba5a9ea4fd077db306699d6b77d4b122a1f5fdc330a105d29ce6fc96ed167e"
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream", type=Path, help="original httpd-2.4.71.tar.bz2")
    parser.add_argument("output", type=Path, help="destination for the normalized .tar.bz2")
    args = parser.parse_args()
    if hashlib.sha512(args.upstream.read_bytes()).hexdigest() != UPSTREAM_SHA512:
        parser.error("Upstream archive differs from the Apache release checksum.")
    if args.upstream.resolve() == args.output.resolve():
        parser.error("Choose separate input and output paths.")

    manifest = Path(__file__).with_name("httpd-files.txt").read_text(encoding="ascii").splitlines()
    if manifest != sorted(set(manifest)):
        parser.error("Manifest paths must be sorted and unique.")
    for name in manifest:
        if not name or name.startswith("/") or any(part in ("", ".", "..") for part in name.split("/")):
            parser.error("Unsafe manifest path.")
    needed = {PREFIX + name for name in manifest}
    selected = {}
    with tarfile.open(args.upstream, "r|bz2") as source:
        for entry in source:
            if entry.name not in needed:
                continue
            if not entry.isfile() or entry.name in selected:
                parser.error("Manifest must resolve to unique regular files.")
            with source.extractfile(entry) as data:
                selected[entry.name] = data.read()
    if set(selected) != needed:
        parser.error("An expected source file is missing.")

    with tarfile.open(args.output, "w:bz2", format=tarfile.USTAR_FORMAT, compresslevel=9) as dest:
        for name in sorted(selected):
            data = selected[name]
            item = tarfile.TarInfo(name)
            item.size = len(data)
            item.mode = 0o644
            # USTAR only. Never carry host ownership, timestamps, extended
            # headers or local names. Package bytes depend only on the release.
            item.uid = item.gid = item.mtime = 0
            item.uname = item.gname = ""
            dest.addfile(item, io.BytesIO(data))
    print(hashlib.sha256(args.output.read_bytes()).hexdigest(), args.output.name)


if __name__ == "__main__":
    main()
