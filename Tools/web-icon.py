"""Regenerate the website icons with: python3 Tools/web-icon.py
Regenerate the desktop icon on macOS: python3 Tools/web-icon.py --desktop
"""

import argparse
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib


def shapes(rim):
    """The shared 16-unit mark, painted back to front as rounded rectangles."""
    yield (0, 0, 16, 16, 3.7, 147)
    yield (rim, rim, 16 - rim, 16 - rim, 3.7 - rim, 36)
    for top, face in [(4, 248), (9, 216)]:
        yield (2.75, top, 13.25, top + 3, 0.95, face)
        yield (4.65 - 0.62, top + 1.5 - 0.62, 4.65 + 0.62, top + 1.5 + 0.62, 0.62, 36)
        yield (9, top + 1, 12, top + 2, 0.5, 36)


def render(size):
    # Draw horizontal spans at 4x resolution, then average coverage and tones.
    # Zero denotes transparent samples. All opaque tones in the mark are nonzero.
    samples = 4
    width = size * samples
    step = 16 / width
    geometry = list(shapes(max(0.35, min(0.7, 16 / size))))
    rows = []
    for row in range(size):
        lines = []
        for subrow in range(samples):
            y = (row * samples + subrow + 0.5) * step
            line = bytearray(width)
            for left, top, right, bottom, radius, tone in geometry:
                if not top <= y <= bottom:
                    continue
                dy = max(top + radius - y, y - bottom + radius, 0)
                inset = radius - math.sqrt(max(0, radius * radius - dy * dy))
                first = math.ceil((left + inset) / step - 0.5)
                stop = math.floor((right - inset) / step - 0.5) + 1
                line[first:stop] = bytes([tone]) * (stop - first)
            lines.extend(line[i::samples] for i in range(samples))
        pixels = bytearray()
        for tones in zip(*lines):
            count = len(tones) - tones.count(0)
            grey = round(sum(tones) / count) if count else 0
            alpha = round(255 * count / len(tones))
            pixels.extend((grey, grey, grey, alpha))
        rows.append(bytes(pixels))
    return rows


def png(rows):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    size = len(rows)
    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    raw = b"".join(b"\x00" + row for row in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"sRGB", b"\x00")
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def dib(rows):
    # ICO bitmaps use bottom-up BGRA rows (RGB channels here are identical),
    # followed by a one-bit transparency mask padded to a multiple of 32 bits.
    size = len(rows)
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, size * size * 4, 0, 0, 0, 0)
    mask = bytearray()
    for row in reversed(rows):
        bits = bytearray(4 * ((size + 31) // 32))
        for col, alpha in enumerate(row[3::4]):
            if alpha == 0:
                bits[col // 8] |= 0x80 >> (col % 8)
        mask.extend(bits)
    return header + b"".join(reversed(rows)) + mask


def desktop_iconset(directory):
    # A 1024px macOS icon has a roughly 100px safe margin. Keep one clear
    # pixel on each side at 16px so the two drive bays remain distinguishable.
    def image(size):
        margin = 1 if size == 16 else round(size * 100 / 1024)
        blank_row = bytes(size * 4)
        gutter = bytes(margin * 4)
        face = render(size - 2 * margin)
        padded = [blank_row] * margin
        padded.extend(gutter + row + gutter for row in face)
        padded.extend([blank_row] * margin)
        return png(padded)

    # Let Apple's iconutil choose the native ICNS encodings, including the
    # legacy small bitmap representations read by Finder and IconServices.
    directory.mkdir(parents=True, exist_ok=True)
    images = {}
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = points * scale
            if pixels not in images:
                images[pixels] = image(pixels)
            suffix = "@2x" if scale == 2 else ""
            path = directory / f"icon_{points}x{points}{suffix}.png"
            path.write_bytes(images[pixels])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--desktop", action="store_true", help="update Resources/AppIcon.icns using macOS iconutil")
    args = parser.parse_args()
    resources = Path(__file__).resolve().parents[1] / "Resources"
    if args.desktop:
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            iconset = work / "AppIcon.iconset"
            desktop_iconset(iconset)
            output = work / "AppIcon.icns"
            subprocess.run(["/usr/bin/iconutil", "-c", "icns", iconset, "-o", output], check=True)
            (resources / "AppIcon.icns").write_bytes(output.read_bytes())
        return
    sizes = (16, 32, 48)
    directory = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
    payload = bytearray()
    for size in sizes:
        data = dib(render(size))
        offset = 6 + 16 * len(sizes) + len(payload)
        directory.extend(struct.pack("<BBBBHHII", size, size, 0, 0, 1, 32, len(data), offset))
        payload.extend(data)
    (resources / "harbor-mark.ico").write_bytes(directory + payload)
    (resources / "harbor-mark.png").write_bytes(png(render(180)))


if __name__ == "__main__":
    main()
