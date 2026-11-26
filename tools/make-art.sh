#!/usr/bin/env bash
# Make the minimap's frame art from FFXIDB's own, as ffxidb-minimap-patches does for its square mode: the plugin's
# round frame (resource 101, extracted by that repo's build into out/round_frame_101.png) turned square by its
# patch/make_square_art.py, then the N tab and the shading fixed up below. The result is art/square_frame.png, which is
# committed: FFXIDB has no square frame, this one is generated here.
#
#   tools/make-art.sh [round_frame_101.png]
#
# FFXIDB_REPO points at ffxidb-minimap-patches (default: the peer checkout). Without the art the mod draws a plain line.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FFX="${FFXIDB_REPO:-$ROOT/../ffxidb-minimap-patches}"
SRC="${1:-$FFX/out/round_frame_101.png}"
[ -f "$SRC" ] || { echo "no $SRC (build ffxidb-minimap-patches first, or pass the round frame PNG)" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
python3 -I "$FFX/patch/make_square_art.py" "$SRC" "$TMP" >/dev/null
mkdir -p "$ROOT/art"

# The N tab comes from the round frame: its rounded top edge lies in the straight top line's rows, a curve of lighter,
# translucent pixels cutting into the line above the tab. Make those rows solid line colour across the tab, as they are
# along the rest of the edge, leaving the letter's own (opaque, light) pixels. Nothing under the line changes.
python3 -I - "$FFX/patch/make_square_art.py" "$TMP/square_frame.png" "$ROOT/art/square_frame.png" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("art", sys.argv[1])
art = importlib.util.module_from_spec(spec)
spec.loader.exec_module(art)
w, h, px = art.load_rgba(sys.argv[2])
def at(x, y):
    i = (y * w + x) * 4
    return bytes(px[i:i + 4])
# The top line: the opaque rows at a column a quarter in, away from the corners and the tab.
ref = w // 4
line = [y for y in range(h // 4) if at(ref, y)[3] == 255]
assert line, "no top line found"
navy = at(ref, line[0])
filled = 0
for x in range(w // 8, w - w // 8):
    for y in line:
        p = at(x, y)
        letter = p[3] == 255 and min(p[:3]) > 200
        if at(ref, y) == navy and p != navy and not letter:
            i = (y * w + x) * 4
            px[i:i + 4] = navy
            filled += 1
# FFXIDB draws the art's translucent parts, the glow outside the line and the haze inside it, as shadow: in game the
# map is darkened by half at the line (the haze's alpha 128) and back to its own colour about 24 texels in, and the scene
# just outside the line is a little darker, though those pixels are stored white. The opaque parts (the line, the N)
# keep their colours. So every translucent pixel becomes black, its alpha kept.
shaded = 0
for i in range(0, len(px), 4):
    if 0 < px[i + 3] < 255:
        px[i:i + 3] = b"\0\0\0"
        shaded += 1
art.save_rgba(sys.argv[3], w, h, px)
print(f"flattened the N tab's top: {filled} pixels in the line's rows {line[0]}..{line[-1]}")
print(f"glow and haze as shadow: {shaded} translucent pixels made black")
PY
echo "art/square_frame.png; insets (top, top+bottom, left, left+right): $(cat "$TMP/square_insets.txt")"
echo "init.lua's LINE_OUT (top inset x 248) must match these insets."
