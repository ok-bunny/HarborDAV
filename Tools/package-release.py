"""Archive the signed application without copying host filesystem metadata."""

import argparse
import plistlib
import subprocess
import zipfile
from pathlib import Path


BUNDLE_FILES = (
    "Contents/Info.plist",
    "Contents/MacOS/HarborDAV",
    "Contents/Helpers/HarborHTTPD",
    "Contents/Resources/AppIcon.icns",
    "Contents/Resources/browser.js",
    "Contents/Resources/matte-grain.png",
    "Contents/Resources/harbor-mark.ico",
    "Contents/Resources/harbor-mark.png",
    "Contents/Resources/licenses/LICENSE-httpd",
    "Contents/Resources/licenses/NOTICE-httpd",
    "Contents/Resources/licenses/LICENSE-pcre2",
    "Contents/_CodeSignature/CodeResources",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Choose a new output file.")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(args.app)], check=True)

    for name in BUNDLE_FILES:
        path = args.app / name
        if path.is_symlink() or not path.is_file():
            parser.error(f"Missing regular bundle file: {name}")
    # Omitting a sealed resource makes the extracted application fail verification.
    with (args.app / "Contents/_CodeSignature/CodeResources").open("rb") as manifest:
        resources = plistlib.load(manifest)
    sealed = set(resources.get("files", {})) | set(resources.get("files2", {}))
    omitted = sorted({"Contents/" + name for name in sealed}.difference(BUNDLE_FILES))
    if omitted:
        parser.error("Signed files missing from the archive allowlist: " + ", ".join(omitted))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.output, "x") as archive:
        for name in BUNDLE_FILES:
            entry = zipfile.ZipInfo("HarborDAV.app/" + name, date_time=(1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            executable = name.startswith(("Contents/MacOS/", "Contents/Helpers/"))
            entry.external_attr = (0o100755 if executable else 0o100644) << 16
            archive.writestr(entry, (args.app / name).read_bytes(), compress_type=zipfile.ZIP_DEFLATED)


if __name__ == "__main__":
    main()
