#!/usr/bin/env python3
"""Make the round dot and the target marker images (art/dot.png, art/target.png).

The HUD draws rectangles; rounding their corners does not work in the classic UI, so the map's round dots are white
PNGs that hud.image tints with each dot's radar colour (its colour is a multiplier). Anti-aliased: each pixel's alpha
is how much of it the shape covers, sampled 4 x 4. Pure standard library.

    tools/make-dots.py [out_dir]     (default: art/ next to this script's folder)
"""
import math
import os
import struct
import sys
import zlib

SIZE = 64          # pixels; drawn far smaller, so the edge stays smooth at any size
# The target: a circle with a plus through it, the plus's arms reaching half the circle's radius past it, so the circle
# is 1 / 1.5 of the image's half side. Lines as a share of the image's half side (the image's own scale, -1..1).
TARGET_RADIUS = 1 / 1.5
TARGET_LINE = 0.2
SUB = 4            # samples per pixel per axis


def coverage(inside):
    """Alpha 0..255 per pixel: the share of SUB x SUB samples for which inside(x, y) holds, x and y from -1 to 1."""
    rows = []
    for py in range(SIZE):
        row = []
        for px in range(SIZE):
            hits = 0
            for sy in range(SUB):
                for sx in range(SUB):
                    x = (px + (sx + 0.5) / SUB) / SIZE * 2 - 1
                    y = (py + (sy + 0.5) / SUB) / SIZE * 2 - 1
                    hits += inside(x, y)
            row.append(round(255 * hits / (SUB * SUB)))
        rows.append(row)
    return rows


def save_white(path, alpha):
    raw = b"".join(b"\0" + b"".join(bytes((255, 255, 255, a)) for a in row) for row in alpha)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "art")
    os.makedirs(out, exist_ok=True)
    save_white(os.path.join(out, "dot.png"), coverage(lambda x, y: math.hypot(x, y) <= 1))
    half = TARGET_LINE / 2

    def target(x, y):
        on_circle = abs(math.hypot(x, y) - (TARGET_RADIUS - half)) <= half
        on_plus = abs(x) <= half or abs(y) <= half
        return on_circle or on_plus

    save_white(os.path.join(out, "target.png"), coverage(target))
    print(f"{out}/dot.png, {out}/target.png ({SIZE} px)")


if __name__ == "__main__":
    main()
