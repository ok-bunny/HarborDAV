"""Regenerate the web icons and matte grain tile with: python3 Tools/web-icon.py
Regenerate the desktop icon on macOS: python3 Tools/web-icon.py --desktop
"""

import argparse
import math
import random
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib


# Each surface has a diagonal gradient. Index zero is transparent.
SURFACES = [
    ((0, 0, 0), (0, 0, 0)),
    ((121, 131, 164), (66, 86, 113)),   # rim
    ((47, 50, 86), (23, 36, 55)),      # indigo case
    ((26, 30, 54), (16, 28, 46)),       # bay shadows
    ((110, 215, 201), (148, 191, 228)),   # upper drive
    ((160, 150, 218), (197, 173, 214)),  # lower drive
    ((42, 51, 83), (31, 45, 68)),       # recessed details
]


def shapes(rim):
    """The shared 16-unit mark, painted back to front as rounded rectangles."""
    yield (0, 0, 16, 16, 3.7, 1)
    yield (rim, rim, 16 - rim, 16 - rim, 3.7 - rim, 2)
    for top, face in [(3.85, 4), (8.75, 5)]:
        yield (2.55, top + 0.28, 13.45, top + 3.65, 1.05, 3)
        yield (2.55, top, 13.45, top + 3.35, 1.05, face)
        yield (4.0, top + 0.96, 5.4, top + 2.36, 0.7, 6)
        yield (9, top + 1.13, 12.08, top + 2.20, 0.535, 6)


def render(size):
    # Supersample the geometry, averaging only covered samples at the outer edge.
    samples = 4
    width = size * samples
    step = 16 / width
    geometry = list(shapes(max(0.21, min(0.52, 10 / size))))
    ramps = []
    for low, high in SURFACES:
        ramps.append([tuple(round(a + (b - a) * t / 255) for a, b in zip(low, high))
                      for t in range(256)])
    rows = []
    for row in range(size):
        lines = []
        for subrow in range(samples):
            y = (row * samples + subrow + 0.5) * step
            line = bytearray(width)
            for left, top, right, bottom, radius, surface in geometry:
                if not top <= y <= bottom:
                    continue
                dy = max(top + radius - y, y - bottom + radius, 0)
                inset = radius - math.sqrt(max(0, radius * radius - dy * dy))
                first = math.ceil((left + inset) / step - 0.5)
                stop = math.floor((right - inset) / step - 0.5) + 1
                line[first:stop] = bytes([surface]) * (stop - first)
            lines.extend(line[i::samples] for i in range(samples))
        pixels = bytearray()
        for col, surfaces in enumerate(zip(*lines)):
            shade = max(0, min(255, round(255 * ((0.81 * col + 0.19 * row + 0.5) / size - 0.12) / 0.76)))
            first = surfaces[0]
            if surfaces.count(first) == len(surfaces):
                pixels.extend((*ramps[first][shade], 255 if first else 0))
            else:
                colors = [ramps[s][shade] for s in surfaces if s]
                pixels.extend(round(sum(channel) / len(colors)) for channel in zip(*colors))
                pixels.append(round(255 * len(colors) / len(surfaces)))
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


def matte_grain(size=64):
    """A seamless, low-opacity neutral grain for both interface backgrounds."""
    rng = random.Random(314159)
    rows = []
    for _ in range(size):
        row = bytearray()
        for _ in range(size):
            tone = rng.choice((34, 247))
            alpha = rng.choice((0, 1, 2, 3, 4, 6, 8))
            row.extend((tone, tone, tone, alpha))
        rows.append(bytes(row))
    return png(rows)


def dib(rows):
    # ICO bitmaps use bottom-up BGRA rows,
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
    bitmap = bytearray()
    for row in reversed(rows):
        bgra = bytearray(row)
        bgra[0::4], bgra[2::4] = row[2::4], row[0::4]
        bitmap.extend(bgra)
    return header + bitmap + mask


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
    (resources / "matte-grain.png").write_bytes(matte_grain())


if __name__ == "__main__":
    main()
