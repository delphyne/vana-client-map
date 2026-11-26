#!/usr/bin/env python3
"""Extract the game's own map point icons from the user's game files, through vana-client.

The game's map draws its points of interest with sprites of the UI library "menu    keytops3" (vana-client's
client/map.rs ICON_SPRITE): 516 home point and telepoint, 517 survival guide, 522 waypoint, Eschan portal, ethereal
ingress and zone line, 523 cavernous maw, 524 beginner, 525 / 526 up / down. A sprite is one or more cells, each a
rectangle of a texture laid onto four screen corners (some turned or rotated) and multiplied by a vertex colour, in
which 128 means 1.0. `vana-client ui-dump` writes the in-game menu file's textures as PNGs and every sprite's cells
in its listing; this lays each sprite's cells out again, at SCALE times the game's size, into a square PNG.

The icons are Square Enix's art, made from the user's own files: written to art/game/, which is not committed.

    tools/extract-icons.py <vana-client binary> [out_dir]      (out_dir default: art/game)
"""
import math
import os
import re
import struct
import subprocess
import sys
import tempfile
import zlib

MENU_FILE = 39542            # the in-game menu file (vana-client dat::ui::MENU_US), keytops3's home
# Files whose textures the sprites use: the menu file, and the icon file (dat::ui::ICONS) with "menu    ustats", which
# ui-dump of the menu file loads as a companion but does not write out.
TEXTURE_FILES = (MENU_FILE, 39551)
LIBRARY = "menu    keytops3"
SCALE = 4                    # output pixels per game pixel
SUB = 3                      # samples per output pixel per axis
# Output name -> sprite id (vana-client client/map.rs ICON_SPRITE, by the kinds' icon ids).
SPRITES = {"home": 516, "guide": 517, "waypoint": 522, "maw": 523, "beginner": 524, "up": 525, "down": 526}

CELL = re.compile(
    r"\[\[(-?\d+), (-?\d+)\], \[(-?\d+), (-?\d+)\], \[(-?\d+), (-?\d+)\], \[(-?\d+), (-?\d+)\]\]"
    r"(\d+)x(\d+)@(\d+),(\d+) f(\d+) \[(\d+), (\d+), (\d+), (\d+)\] b\[(\d+), (\d+), (\d+), (\d+)\] (.+?)(?= \| |$)"
)


def load_png(path):
    """An 8-bit RGBA or RGB PNG as (w, h, rows of [r, g, b, a])."""
    d = open(path, "rb").read()
    i, idat = 8, b""
    while i < len(d):
        n, = struct.unpack(">I", d[i:i + 4])
        kind, body = d[i + 4:i + 8], d[i + 8:i + 8 + n]
        if kind == b"IHDR":
            w, h = struct.unpack(">II", body[:8])
            depth, ctype, interlace = body[8], body[9], body[12]
            if depth != 8 or ctype not in (2, 6) or interlace:
                raise ValueError(f"{path}: unsupported PNG (depth {depth}, type {ctype}, interlace {interlace})")
        elif kind == b"IDAT":
            idat += body
        i += 12 + n
    bpp = 4 if ctype == 6 else 3
    raw, stride = zlib.decompress(idat), w * bpp
    prev, rows = bytearray(stride), []
    for y in range(h):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if f == 1:
                line[x] = (line[x] + a) & 255
            elif f == 2:
                line[x] = (line[x] + b) & 255
            elif f == 3:
                line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append([tuple(line[x:x + bpp]) + ((255,) if bpp == 3 else ()) for x in range(0, stride, bpp)])
        prev = line
    return w, h, rows


def save_png(path, w, h, pixels):
    raw = b"".join(b"\0" + b"".join(bytes(p) for p in pixels[y * w:(y + 1) * w]) for y in range(h))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def sprite_cells(listing, sprite):
    """The cells of sprite `sprite` in LIBRARY, as dicts."""
    in_lib = False
    for line in listing.splitlines():
        if line.startswith("library "):
            in_lib = line.startswith(f'library "{LIBRARY}"')
        elif in_lib and line.startswith(f"  sprite {sprite}:"):
            cells = []
            for m in CELL.finditer(line):
                v = list(map(int, m.groups()[:21]))
                cells.append({
                    "corners": [(v[0], v[1]), (v[2], v[3]), (v[4], v[5]), (v[6], v[7])],  # TL, TR, BL, BR of the rect
                    "size": (v[8], v[9]), "uv": (v[10], v[11]),
                    "colour": [c / 128 for c in v[13:17]], "additive": v[17] == 1,
                    "texture": m.group(22),
                })
            return cells
    raise KeyError(f"sprite {sprite} not in {LIBRARY}")


def sample(tex, u, v):
    """Bilinear sample of texture rows at (u, v) in texel units, straight RGBA floats 0..1; outside: transparent."""
    w, h, rows = tex
    u, v = u - 0.5, v - 0.5
    x0, y0 = math.floor(u), math.floor(v)
    fx, fy = u - x0, v - y0
    acc = [0.0] * 4
    for dy, wy in ((0, 1 - fy), (1, fy)):
        for dx, wx in ((0, 1 - fx), (1, fx)):
            x, y = min(max(x0 + dx, 0), w - 1), min(max(y0 + dy, 0), h - 1)
            r, g, b, a = rows[y][x]
            k = wx * wy * a / 255
            acc[0] += r / 255 * k
            acc[1] += g / 255 * k
            acc[2] += b / 255 * k
            acc[3] += k
    if acc[3] <= 0:
        return (0.0, 0.0, 0.0, 0.0)
    return (acc[0] / acc[3], acc[1] / acc[3], acc[2] / acc[3], acc[3])


def render(cells, textures):
    """The sprite as a square RGBA image, SCALE pixels per game pixel, centred on its cells' bounds."""
    xs = [x for c in cells for x, _ in c["corners"]]
    ys = [y for c in cells for _, y in c["corners"]]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    side = max(x1 - x0, y1 - y0)
    n = int(math.ceil(side * SCALE))
    ox, oy = x0 - (side - (x1 - x0)) / 2, y0 - (side - (y1 - y0)) / 2
    # Per cell: the inverse of the affine map texel (s, t) -> TL + s / w * (TR - TL) + t / h * (BL - TL).
    maps = []
    for c in cells:
        (tlx, tly), (trx, try_), (blx, bly), _ = c["corners"]
        w, h = c["size"]
        ax, ay, bx, by = (trx - tlx) / w, (try_ - tly) / w, (blx - tlx) / h, (bly - tly) / h
        det = ax * by - bx * ay
        maps.append((c, tlx, tly, ax, ay, bx, by, det))
    out = []
    for py in range(n):
        for px in range(n):
            acc = [0.0] * 4
            for sy in range(SUB):
                for sx in range(SUB):
                    X = ox + (px + (sx + 0.5) / SUB) / SCALE
                    Y = oy + (py + (sy + 0.5) / SUB) / SCALE
                    col = [0.0, 0.0, 0.0, 0.0]  # premultiplied, cells over each other in order
                    for c, tlx, tly, ax, ay, bx, by, det in maps:
                        if det == 0:
                            continue
                        dx, dy = X - tlx, Y - tly
                        s = (dx * by - bx * dy) / det
                        t = (ax * dy - dx * ay) / det
                        w, h = c["size"]
                        if not (0 <= s < w and 0 <= t < h):
                            continue
                        r, g, b, a = sample(textures[c["texture"]], c["uv"][0] + s, c["uv"][1] + t)
                        k = c["colour"]
                        r, g, b = min(1, r * k[0]), min(1, g * k[1]), min(1, b * k[2])
                        a = min(1, a * k[3])
                        if c["additive"]:
                            # Light added to what is under it: as a straight colour, its brightness is its opacity.
                            light = max(r * a, g * a, b * a)
                            if light <= 0:
                                continue
                            r, g, b, a = r * a / light, g * a / light, b * a / light, light
                        col = [r * a + col[0] * (1 - a), g * a + col[1] * (1 - a), b * a + col[2] * (1 - a),
                               a + col[3] * (1 - a)]
                    for i in range(4):
                        acc[i] += col[i]
            a = acc[3] / (SUB * SUB)
            if a <= 0:
                out.append((0, 0, 0, 0))
            else:
                out.append(tuple(round(min(1, acc[i] / acc[3]) * 255) for i in range(3)) + (round(a * 255),))
    return n, out


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    vana = sys.argv[1]
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(root, "art", "game")
    with tempfile.TemporaryDirectory() as tmp:
        dumps = []
        for file_id in TEXTURE_FILES:
            dump = os.path.join(tmp, str(file_id))
            r = subprocess.run([vana, "ui-dump", "--id", str(file_id), "--out", dump], capture_output=True, text=True)
            if r.returncode != 0:
                sys.exit(f"{vana} ui-dump --id {file_id} failed:\n{r.stderr.strip()[-2000:]}")
            dumps.append(dump)
        listing = open(os.path.join(dumps[0], "listing.txt"), encoding="utf-8").read()

        def texture(name):
            for dump in dumps:
                path = os.path.join(dump, "img_" + name.replace(" ", "_") + ".png")
                if os.path.exists(path):
                    return load_png(path)
            raise FileNotFoundError(f"texture {name!r} in none of files {TEXTURE_FILES}")

        textures = {}
        os.makedirs(out, exist_ok=True)
        for name, sprite in SPRITES.items():
            cells = sprite_cells(listing, sprite)
            for c in cells:
                if c["texture"] not in textures:
                    textures[c["texture"]] = texture(c["texture"])
            n, pixels = render(cells, textures)
            save_png(os.path.join(out, f"poi_{name}.png"), n, n, pixels)
            print(f"{out}/poi_{name}.png: sprite {sprite}, {len(cells)} cell(s), {n}x{n}")


if __name__ == "__main__":
    main()
