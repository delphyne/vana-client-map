#!/usr/bin/env python3
"""Make the round dot, the target marker, the waypoint star and the map point glyphs (art/dot.png, art/target.png,
art/way.png, art/poi_*.png).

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
# The waypoint star: its inner corners' radius as a share of its points', the gold fill's size inside the dark edge,
# and the two colours.
WAY_INNER = 0.52
WAY_FILL = 0.74
WAY_FILL_COLOUR = (255, 214, 64)
WAY_EDGE_COLOUR = (56, 30, 0)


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
    save_coloured(path, alpha, lambda px, py: (255, 255, 255))


def save_coloured(path, alpha, colour):
    """An RGBA PNG: each pixel's alpha from `alpha`, its colour from colour(px, py)."""
    raw = b"".join(b"\0" + b"".join(bytes((*colour(px, py), a)) for px, a in enumerate(row)) for py, row in enumerate(alpha))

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

    # Map points of interest (FFXIDB's `style glyph`: simple shapes, tinted per kind in init.lua).
    line = 0.22

    def open_book(x, y):
        ax = abs(x)
        cover_top, cover_bottom = 0.5, 0.66
        if cover_top <= y <= cover_bottom:
            return ax <= 0.95                        # the covers, flat on each side
        # Pages: from the spine (a thin gap down the middle) to their outer edge, above the covers with a thin gap.
        if ax < 0.04 or ax > 0.86 or y > cover_top - 0.06:
            return False
        t = ax / 0.86
        # The top: low where the pages leave the spine, up to an arch a third of the way out, then down gently.
        top = 0.28 - 0.78 * math.sin(math.pi * (0.18 + 0.72 * t)) ** 0.6
        return y >= top
    glyphs = {
        # A crystal: a diamond a little taller than wide.
        "crystal": lambda x, y: abs(x) / 0.72 + abs(y) <= 0.95,
        # A book open near the middle, resting on its spine: the covers flat along the bottom, reaching a little
        # past the pages, and over them the two page blocks, their tops arched as an unbroken spine holds them.
        "book": open_book,
        "ring": lambda x, y: 0.9 - line <= math.hypot(x, y) <= 0.9,
        "frame": lambda x, y: max(abs(x), abs(y)) <= 0.85 and max(abs(x), abs(y)) >= 0.85 - line,
        "up": lambda x, y: y <= 0.75 and abs(x) <= (y + 0.85) * 0.55,
        "down": lambda x, y: y >= -0.75 and abs(x) <= (0.85 - y) * 0.55,
    }
    for name, inside in glyphs.items():
        save_white(os.path.join(out, f"poi_{name}.png"), coverage(inside))

    # The beginner points: the game's New Adventurer mark, a fletching of two vanes in a V pointing down, split down the
    # middle, the left vane yellow and the right green. Coloured here, so the mod draws it untinted (a white tint).
    def fletching(x, y):
        ax = abs(x)
        if ax < 0.05 or ax > 0.75:          # the split down the middle, and the outer edges
            return False
        top = -0.85 + (0.85 - 0.45) * (0.75 - ax) / 0.75  # the notch: from the corners down to the middle
        bottom = 0.1 + (0.9 - 0.1) * (0.75 - ax) / 0.75   # the point: from the sides down to the middle
        return top <= y <= bottom

    def vane_colour(px, py):
        return (255, 210, 0) if px < SIZE // 2 else (60, 185, 80)

    save_coloured(os.path.join(out, "poi_fletching.png"), coverage(fletching), vane_colour)

    # A waypoint: a five-pointed star, one point up, gold with a dark edge so it shows on any map. A fat star (its
    # inner corners at WAY_INNER of the points' radius), since its order number is drawn over its middle. Coloured
    # here, so the mod draws it untinted; its alpha still fades it.
    def star(radius):
        corners = [(radius * (1 if i % 2 == 0 else WAY_INNER) * math.sin(i * math.pi / 5),
                    -radius * (1 if i % 2 == 0 else WAY_INNER) * math.cos(i * math.pi / 5)) for i in range(10)]

        def inside(x, y):
            hit = False
            for (x1, y1), (x2, y2) in zip(corners, corners[1:] + corners[:1]):
                if (y1 > y) != (y2 > y) and x < x1 + (y - y1) * (x2 - x1) / (y2 - y1):
                    hit = not hit
            return hit
        return inside

    outer, fill = coverage(star(1.0)), coverage(star(WAY_FILL))

    def way_colour(px, py):
        t = fill[py][px] / max(1, outer[py][px])
        return tuple(round(e + (f - e) * t) for e, f in zip(WAY_EDGE_COLOUR, WAY_FILL_COLOUR))

    save_coloured(os.path.join(out, "way.png"), outer, way_colour)
    print(f"{out}/dot.png, {out}/target.png, {out}/way.png, {out}/poi_{{{','.join(glyphs)},fletching}}.png ({SIZE} px)")


if __name__ == "__main__":
    main()
