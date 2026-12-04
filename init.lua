-- Map: a square minimap for vana-client that can be dragged anywhere on the screen in either interface and sized
-- apart from the UI's scale (the client's own minimap sits in an edge window, fixed in its corner in the classic UI).
-- Drawn with HUD elements only: the client's map image and marker (hud.map), FFXIDB's square frame art over it, the
-- compass radar's dots with the hovered one's name, a ring on the target, a plus at the Wide Scan target, numbered
-- stars at the waypoints dropped with a right click, and the map position, placed as FFXIDB places its coordinate
-- label.
--
-- HUD sizes are window pixels and do not follow the UI's scale; texts do, so text sizes are divided by it. Position,
-- zoom and the lock are kept in storage.account; everything else is a setting (mod.toml).

local SPAN_MIN, SPAN_MAX, SPAN_DEFAULT = 48, 512, 160 -- map pixels across
local IMAGE = 512                                     -- the map image's side in map pixels
local MARGIN = 20                                     -- the default place's distance from the top right corner
local MAX_DOTS = 160
local LINE = { 200, 180, 140, 230 }                   -- the plain frame line without the art
local TRACK = { 255, 90, 60, 255 }

-- FFXIDB's square frame (tools/make-art.sh), laid as FFXIDB lays it, from the outside in: the frame's blue line, its
-- light haze (the inner glow, where FFXIDB's mask fades the map in), and the map, which reaches from the line's inner
-- edge across to the other side. In texels of the 248-texel frame: the line's opaque part is 19..23
-- (make_square_art.py's insets, 19 / 248 = 0.076613), and FFXIDB's 200-texel mask, centred, starts at 24, the line's
-- inner edge. So the map square is 200 texels wide and the frame quad 248 around it, the map's side being w here.
local FRAME_ART = "art/square_frame.png"
local TEX, MASK = 248, 200
local LINE_OUT, LINE_IN = 19, 24 -- the line's outer edge and inner edge, in frame texels

-- Marks other mods put on the maps (mods.call("map", "mark", id, { x, z, colour })): this many at once.
local MARK_MAX = 4
local FIXED = { "map", "map_me", "ring", "track_h", "track_v", "frame", "line", "coords", "hover" }

-- The full-screen map (//vmap full), as FFXIDB's: no frame, a square centred on the screen.
local FULL_SPAN_MIN = 32       -- the closest zoom, map pixels across
local FULL_MAX_DOTS = 400
local FULL_FADE = 0.5          -- seconds the opacity takes from one setting to the other (FFXIDB's FADE_MS)
local FULL_STOP_GRACE = 0.15   -- still "moving" this long after the map position last changed (STOP_GRACE_MS)
local FULL_FIXED = { "full_map", "full_me", "full_ring", "full_track_h", "full_track_v", "full_label" }
for i = 1, MARK_MAX do
  FIXED[#FIXED + 1] = "mark" .. i
  FULL_FIXED[#FULL_FIXED + 1] = "fmark" .. i
end
-- The pointer label (FFXIDB's PointerIdle): hidden from opening until the mouse first moves, then shown while it moves
-- and this long after, then faded out over the next POINTER_FADE seconds, text and box alike.
local POINTER_IDLE, POINTER_FADE = 5.0, 0.5
-- A move counts once the pointer is this many window pixels from where the last one left it: on a high-resolution
-- window a resting hand still nudges it a pixel or two, which would keep the label from ever fading.
local POINTER_DEAD_ZONE = 3
-- The gamepad (FFXIDB's): at full push the map slides PAD_PAN of the square's side a second (its 1500 pixels a second
-- on a 1080-line screen) and zooms by PAD_ZOOM a second; a long frame counts as PAD_MAX_DT.
local PAD_PAN, PAD_ZOOM, PAD_MAX_DT = 1.4, 2.5, 0.1
local PAD_BUTTONS = {
  RB = "rb", LB = "lb", LT = "lt", RT = "rt", A = "a", B = "b", X = "x", Y = "y", L3 = "l3", R3 = "r3",
  Start = "start", Back = "back", Up = "up", Down = "down", Left = "left", Right = "right",
}

-- Waypoints: a route of places dropped on a map with a right click, each a star (tools/make-dots.py) with its place
-- in the order on it. Ours alone: nothing is sent, and the Wide Scan target's plus has no part in it.
local WAY_ART = "art/way.png"
local WAY_MAX = 20                      -- waypoints in a zone, and stars in each map's pool
local WAY_REST = 0.8                    -- the size of the stars after the next one, against its
local WAY_REST_ALPHA = 215
local WAY_NUMBER = 0.42                 -- the number's line height against the star's size
local WAY_NUMBER_COLOUR = { 40, 20, 0, 255 }
local WAY_NUMBER_EDGE = { 255, 214, 64, 255 } -- the star's gold, round a number wider than the star's middle
local WAY_PLAIN = { 255, 214, 64, 255 } -- without the art: a square in this colour
local way_art = false -- art/way.png loaded

local has_art = false -- art/square_frame.png loaded
-- Round dots and rings: white images (tools/make-dots.py) tinted with each dot's colour. The HUD's rounded rectangles
-- are square in the classic UI. Without the images, square rectangles.
local DOT_ART, TARGET_ART = "art/dot.png", "art/target.png"
-- The target marker: a circle the old ring's size with a plus through it, its arms reaching half the circle's radius
-- past it (tools/make-dots.py), so the image is this many times the circle's diameter.
local TARGET_REACH = 1.5
-- The target circle's diameter, as a multiple of the dot's size.
local TARGET_SIZE = 3.25
local round_dots = false
local hide_points     -- defined with the map points below; hide() above it needs it
local shown = false   -- the fixed elements are visible
local shown_dots = 0  -- dot1..dotN are visible
local drag            -- while the left button drags it: { ox, oy, x, y }
local coords_off      -- the label box's top left relative to the text's x, y, as drawn last frame
local coords_tx, coords_ty -- where the label's text was put last frame
-- While the full-screen map is open: { zone, number, cx, cy (map coordinates of the view's centre), span, alpha (now),
-- moved_at (clock() of the last position change), last_x, last_y, shown_dots, drag, pointer ({x, y} last frame),
-- pointer_moved_at (clock() of the pointer's last move; nil until it first moves) }
local full
-- Whether the full map's elements are drawn over the windows (Full Map Over Windows; hud's `top`), as last applied.
local full_top = false

-- Sizes and places ------------------------------------------------------------------------------------------------

-- What Map Scale (and the UI's scale, when followed) multiplies pixel sizes and offsets by.
local function unit()
  local u = settings.get("scale")
  if settings.get("follow_ui") then u = u * hud.screen().ui_scale end
  return u
end

local function side()
  return math.max(40, math.floor(settings.get("size") * unit() + 0.5))
end

-- Keeps the map, and the frame that reaches (TEX - MASK) / 2 texels past it on each side, on the screen.
local function clamp_on_screen(x, y, w)
  local scr = hud.screen()
  local m = (TEX - MASK) / 2 * w / MASK
  return math.max(m, math.min(scr.width - w - m, x)), math.max(m, math.min(scr.height - w - m, y))
end

-- The saved place counts from the nearer edges, so a map in the bottom right stays there when the window resizes.
local function place(w)
  local scr = hud.screen()
  local p = storage.account.pos
  local x, y
  if p then
    x = p.right and (scr.width - p.x - w) or p.x
    y = p.bottom and (scr.height - p.y - w) or p.y
  else
    x, y = scr.width - w - MARGIN, MARGIN
  end
  x, y = clamp_on_screen(x, y, w)
  return math.floor(x + 0.5), math.floor(y + 0.5)
end

local function remember(x, y, w)
  local scr = hud.screen()
  local right = x + w / 2 > scr.width / 2
  local bottom = y + w / 2 > scr.height / 2
  storage.account.pos = {
    right = right, bottom = bottom,
    x = right and (scr.width - x - w) or x,
    y = bottom and (scr.height - y - w) or y,
  }
  storage.save()
end

local function span()
  return math.max(SPAN_MIN, math.min(SPAN_MAX, storage.account.span or SPAN_DEFAULT))
end

-- "#AARRGGBB" or "#RRGGBB" (the # optional), as FFXIDB writes colours; the default when it does not parse.
local function colour_of(text, default)
  local h = tostring(text or ""):gsub("^#", "")
  if #h == 6 then h = "FF" .. h end
  if #h ~= 8 or not h:match("^%x+$") then return default end
  local v = tonumber(h, 16)
  return { (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff, (v >> 24) & 0xff }
end

-- A text size (a multiple of the UI's normal 16-unit line) for a line this many window pixels tall.
local function text_size(px)
  return math.max(0.25, math.min(8, px / (16 * hud.screen().ui_scale)))
end

-- Where to put a pointer label's text so that its box stays inside the window: (tx, ty) when it fits there, else
-- moved in from the edge it would cross. The box's size and its offset from the text's x, y come from last frame's
-- drawing (hud.bounds); the first frame, and a frame whose text changed, estimate the width. Also keeps x and y from
-- going negative, which hud reads as counted from the right or bottom edge.
local label_at = {} -- by element id: where its text was put last frame, and the text
local function label_place(id, tx, ty, text, size)
  local scr = hud.screen()
  local s = scr.ui_scale
  local line = 16 * s * size
  local ox, oy = -4 * s, -2 * s
  local bw, bh = #text * line * 0.55 + 8 * s, line * 1.25 + 4 * s
  local last, b = label_at[id], hud.bounds(id)
  if last and b and b.w > 0 then
    ox, oy, bh = b.x - last.x, b.y - last.y, b.h
    bw = last.text == text and b.w or b.w * #text / math.max(1, #last.text)
  end
  local x = math.max(0, math.min(scr.width - bw, tx + ox)) - ox
  local y = math.max(0, math.min(scr.height - bh, ty + oy)) - oy
  x, y = math.max(0, math.floor(x + 0.5)), math.max(0, math.floor(y + 0.5))
  label_at[id] = { x = x, y = y, text = text }
  return x, y
end

-- The target's marker about (sx, sy): its circle r pixels across, in the target's own dot colour, the plus reaching
-- past it. Without the images, a white square outline r across.
local function ring_at(id, sx, sy, r, d, colour)
  if round_dots then
    local s = r * TARGET_REACH
    hud.set(id, { visible = true, x = sx - s / 2, y = sy - s / 2, w = s, h = s, colour = colour })
  else
    hud.set(id, { visible = true, x = sx - r / 2, y = sy - r / 2, w = r, h = r, line = math.max(1, d / 3) })
  end
end

-- Our marker: an arrowhead drawn with hud.tri, above the map points and dots, pointing the way we face. The client's
-- own marker (hud.map's `me`) draws only with the map image, under them; on a map element of its own with alpha 0 it
-- is drawn as over no map, light on the parchment. Two triangles each for the fill and, under it, a light edge a
-- little larger, so it shows on the parchment and on dark ground alike. Without hud.tri, the client's marker.
local ME_FILL = { 140, 22, 12, 255 }
local ME_EDGE = { 255, 236, 200, 235 }
local me_tris = false -- hud.tri exists: our arrow, not the client's marker
-- Its elements, the edge first (drawn under the fill on the same layer); in FIXED / FULL_FIXED only when made.
local ARROW_PARTS = { "_edge1", "_edge2", "_fill1", "_fill2" }

-- The arrow's corners, `len` window pixels from tip to tail, about (0, 0) at its middle, facing `heading` (0 east,
-- pi/2 south: screen y goes down, as south does on the map), grown by `grow` pixels all round: tip, left, notch, right.
local function arrow(len, heading, grow)
  local c, s = math.cos(heading), math.sin(heading)
  local function at(f, l) -- f forward, l to the left, in units of len
    return (f * len) * c + (l * len) * s, (f * len) * s - (l * len) * c
  end
  local g = grow / len
  local tx, ty = at(0.55 + g * 1.6, 0)
  local lx, ly = at(-0.45 - g, 0.42 + g * 1.2)
  local nx, ny = at(-0.2 - g * 0.4, 0)
  local rx, ry = at(-0.45 - g, -0.42 - g * 1.2)
  return tx, ty, lx, ly, nx, ny, rx, ry
end

local function arrow_part(id, x, y, tx, ty, ax, ay, nx, ny, colour)
  hud.set(id, { visible = true, x = x, y = y, x1 = tx, y1 = ty, x2 = ax, y2 = ay, x3 = nx, y3 = ny, colour = colour })
end

-- Draws pool `prefix` (prefix_edge1.., prefix_fill1..) at (x, y), `len` long, filled with `fill` (our marker's red
-- when nil); nil x hides it.
local function draw_arrow(prefix, x, y, len, heading, fill)
  if not x then
    for _, part in ipairs(ARROW_PARTS) do hud.set(prefix .. part, { visible = false }) end
    return
  end
  local edge = math.max(1, len / 8)
  local tx, ty, lx, ly, nx, ny, rx, ry = arrow(len, heading, edge)
  arrow_part(prefix .. "_edge1", x, y, tx, ty, lx, ly, nx, ny, ME_EDGE)
  arrow_part(prefix .. "_edge2", x, y, tx, ty, nx, ny, rx, ry, ME_EDGE)
  tx, ty, lx, ly, nx, ny, rx, ry = arrow(len, heading, 0)
  arrow_part(prefix .. "_fill1", x, y, tx, ty, lx, ly, nx, ny, fill or ME_FILL)
  arrow_part(prefix .. "_fill2", x, y, tx, ty, nx, ny, rx, ry, fill or ME_FILL)
end

-- Showing and hiding --------------------------------------------------------------------------------------------------

local function make()
  -- Our marker goes over the map points, as in FFXIDB: the map draws without it, and our arrow (above) over them. A
  -- client without hud.tri gets its own marker on a second map, its image transparent: light, but above the points.
  me_tris = hud.tri ~= nil
  if me_tris and FIXED[#FIXED] ~= "me_fill2" then
    for _, part in ipairs(ARROW_PARTS) do
      FIXED[#FIXED + 1] = "me" .. part
      FULL_FIXED[#FULL_FIXED + 1] = "fme" .. part
    end
  end
  hud.map("map", { visible = false, layer = 1, me = false })
  hud.map("map_me", { visible = false, layer = 4, me = not me_tris, alpha = 0 })
  if me_tris then
    for _, part in ipairs(ARROW_PARTS) do hud.tri("me" .. part, { visible = false, layer = 4 }) end
  end
  round_dots = pcall(hud.image, "dot1", { visible = false, layer = 2, path = DOT_ART })
    and pcall(hud.image, "ring", { visible = false, layer = 3, path = TARGET_ART })
  for i = 1, MAX_DOTS do
    if round_dots then
      hud.image("dot" .. i, { visible = false, layer = 2, path = DOT_ART })
    else
      hud.rect("dot" .. i, { visible = false, layer = 2 })
    end
  end
  if not round_dots then hud.rect("ring", { visible = false, layer = 3, line = 2, colour = { 255, 255, 255, 235 } }) end
  has_art = pcall(hud.image, "frame", { visible = false, layer = 5, path = FRAME_ART })
  if not has_art then hud.rect("frame", { visible = false }) end
  hud.rect("line", { visible = false, layer = 5, line = 2, colour = LINE })
  hud.rect("track_h", { visible = false, layer = 6, colour = TRACK })
  hud.rect("track_v", { visible = false, layer = 6, colour = TRACK })
  -- Other mods' marks, over the Wide Scan plus: the target image (circle and plus), else a square outline.
  local function mark_pool(prefix, layer)
    for i = 1, MARK_MAX do
      if round_dots then
        hud.image(prefix .. i, { visible = false, layer = layer, path = TARGET_ART })
      else
        hud.rect(prefix .. i, { visible = false, layer = layer, line = 2 })
      end
    end
  end
  mark_pool("mark", 6)
  way_art = pcall(hud.image, "ways1", { visible = false, layer = 6, path = WAY_ART })
  local function way_pool(prefix, layer, fixed)
    -- The stars, then the numbers: on one layer elements draw in the order they are made.
    for i = 1, WAY_MAX do
      if way_art then
        hud.image(prefix .. "s" .. i, { visible = false, layer = layer, path = WAY_ART })
      else
        hud.rect(prefix .. "s" .. i, { visible = false, layer = layer, colour = WAY_PLAIN })
      end
      fixed[#fixed + 1] = prefix .. "s" .. i
    end
    for i = 1, WAY_MAX do
      hud.text(prefix .. "t" .. i, {
        visible = false, layer = layer, align = "center", font = "bold",
        colour = WAY_NUMBER_COLOUR, outline = WAY_NUMBER_EDGE,
      })
      fixed[#fixed + 1] = prefix .. "t" .. i
    end
  end
  if FIXED[#FIXED] ~= "wayt" .. WAY_MAX then
    way_pool("way", 6, FIXED)
    way_pool("fway", 23, FULL_FIXED)
  end
  hud.text("coords", { visible = false, layer = 7, align = "left", shadow = true })
  hud.text("hover", { visible = false, layer = 8, align = "left", bg = { 0, 0, 0, 190 }, shadow = true })

  hud.map("full_map", { visible = false, layer = 20, me = false })
  hud.map("full_me", { visible = false, layer = 23, me = not me_tris, alpha = 0 })
  if me_tris then
    for _, part in ipairs(ARROW_PARTS) do hud.tri("fme" .. part, { visible = false, layer = 23 }) end
  end
  for i = 1, FULL_MAX_DOTS do
    if round_dots then
      hud.image("fdot" .. i, { visible = false, layer = 21, path = DOT_ART })
    else
      hud.rect("fdot" .. i, { visible = false, layer = 21 })
    end
  end
  if round_dots then
    hud.image("full_ring", { visible = false, layer = 22, path = TARGET_ART })
  else
    hud.rect("full_ring", { visible = false, layer = 22, line = 2, colour = { 255, 255, 255, 235 } })
  end
  hud.rect("full_track_h", { visible = false, layer = 23, colour = TRACK })
  hud.rect("full_track_v", { visible = false, layer = 23, colour = TRACK })
  mark_pool("fmark", 23)
  hud.text("full_label", { visible = false, layer = 24, align = "left", bg = { 0, 0, 0, 190 }, shadow = true })

  if me_tris then
    for _, part in ipairs(ARROW_PARTS) do hud.tri("wa" .. part, { visible = false, layer = 9 }) end
  end
  hud.text("wa_text", {
    visible = false, layer = 9, align = "center", font = "bold", colour = { 255, 255, 255, 255 },
    outline = { 0, 0, 0, 220 },
  })
end

-- A monster's dot, where the radar has every monster grey: red, or purple when somebody else has claimed it (not us,
-- our party or alliance); a fallen one keeps the radar's colour. Whether a kind of monster attacks on sight is not
-- something the server tells the client, so every monster free to fight is red.
local MOB = { 224, 48, 48, 255 }
local MOB_OTHERS = { 153, 102, 255, 255 }

-- The ids a claim counts as ours for: us, our party and alliance.
local function our_ids(me)
  local ids = { [me.id] = true }
  for _, m in ipairs(game.party()) do ids[m.id] = true end
  return ids
end

-- A dot's colour: the radar's, but a monster's by its claim.
local function dot_colour(e, ours)
  if e.kind == "mob" and e.status ~= 2 and e.status ~= 3 then
    local claim = e.claim or 0
    return claim ~= 0 and not ours[claim] and MOB_OTHERS or MOB
  end
  local c = math.tointeger(e.radar) or 0xffffff
  return { (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff, 255 }
end

local function hide_dots(from)
  for i = from, shown_dots do hud.set("dot" .. i, { visible = false }) end
  shown_dots = math.min(shown_dots, from - 1)
end

local function hide()
  if shown then
    for _, id in ipairs(FIXED) do hud.set(id, { visible = false }) end
    shown = false
  end
  hide_dots(1)
  hide_points("poi")
end

local function game_map_open()
  local ok, open = pcall(ui.native.windows)
  if not ok then return false end
  for _, name in ipairs(open) do
    if name == "map" then return true end
  end
  return false
end

-- The map to draw, or nil where none should show: switched off, no map, a map left over from the zone before (the
-- client keeps the last one in a Mog House, which has no map grid), the interface hidden, the game's map open, an event.
local function map_to_show(info)
  if not settings.get("on") then return nil end
  local ok, m = pcall(game.map)
  if not ok or not m then return nil end
  if m.zone ~= game.zone() or not info.map_grid then return nil end
  if ui.native.interface_hidden() then return nil end
  if settings.get("hide_on_map") and game_map_open() then return nil end
  if settings.get("hide_on_event") and info.event then return nil end
  return m
end

-- Map points of interest -----------------------------------------------------------------------------------------------
-- The points the game's map marks (FFXIDB's icons), from the game's own data as vana-client reads it (dat/tpoints.rs):
-- file 55504 holds item records 0xf600..0xf613, 0x1400 bytes each (0xc00 in older files), every byte rotated right by
-- 5; from byte 4 of a record, 32 points of 20 bytes: u16 id, u16 kind, u16 zone (0: empty), u8 map key, u8 mask bit,
-- i32 x, z, y in thousandths of a yalm. Whether one is available (a registered home point, a read guide) is a bit in
-- the server's 0x063 type 6 reply, 64 bytes from offset 8, which the game asks for when its map opens: this mod only
-- listens for it (never asks) and keeps the last one per character.

local POI_FILE, POI_RECORDS, POI_PER_RECORD, POI_SIZE = 55504, 20, 32, 20
local POI_MAX = 48                 -- drawn per map at most
local POI_BLINK, POI_BLINK_ON = 1.0, 0.5 -- seconds (FFXIDB's ICON_BLINK_PERIOD_MS, ICON_BLINK_ON_MS)
local POI_ZOOM_IN, POI_ZOOM_OUT = 0.75, 0.35 -- FFXIDB's zoomcurve and shrinkcurve
-- A locked point is greyed, as the game draws it from a grey palette, rather than faded: faded, a pale icon vanished
-- on the parchment. The blink takes it from strong to weak, never to nothing.
local POI_LOCKED, POI_LOCKED_ON, POI_LOCKED_OFF = { 110, 110, 110 }, 235, 110 -- 15 % lighter than the first 85
-- By kind (the game's table, tpoints::KINDS): name, glyph, tint, the mask's byte offset (nil: always available), exit,
-- and the game's own icon (art/game/poi_<name>.png, extracted by tools/extract-icons.py: the sprite the game's map
-- draws for the kind, client/map.rs ICON_SPRITE). The glyphs are white and take the tint, except one drawn in its own
-- colours, which a white tint leaves as it is; the game's icons are drawn in their own colours too.
local POI_KINDS = {
  [0] = { "Home Point", "crystal", { 120, 205, 255 }, 0x00, false, "home" },
  { "Telepoint", "crystal", { 190, 150, 255 }, 0x30, false, "home" },
  { "Survival Guide", "book", { 185, 105, 40 }, 0x10, false, "guide" }, -- leather brown: pale vanished on parchment
  { "Waypoint", "crystal", { 120, 255, 205 }, 0x20, false, "waypoint" },
  -- The New Adventurer mark, coloured in its image (yellow and green vanes), so tinted white: drawn as it is.
  { "Beginner", "fletching", { 255, 255, 255 }, nil, false, "beginner" },
  { "Zone Line", "frame", { 255, 255, 255 }, nil, true, "waypoint" },
  { "Cavernous Maw", "ring", { 205, 130, 255 }, nil, false, "maw" },
  { "Up", "up", { 255, 255, 255 }, nil, true, "up" },
  { "Down", "down", { 255, 255, 255 }, nil, true, "down" },
  { "Cavernous Maw", "ring", { 205, 130, 255 }, 0x34, false, "maw" },
  { "Eschan Portal", "crystal", { 255, 175, 95 }, 0x38, false, "waypoint" },
  { "Ethereal Ingress", "crystal", { 255, 125, 205 }, nil, false, "waypoint" },
}
local WHITE = { 255, 255, 255 }

local poi_by_zone      -- zone -> list of points; nil until read (res.dat is not available in the lobby)
local poi_shown = {}   -- pool prefix -> how many of its elements are visible
local poi_paths = {}   -- element id -> the image it was made with
local game_icon_missing = {} -- art/game/poi_<name>.png that would not load: the glyph stands in

local function kind_of(k)
  return POI_KINDS[k] or POI_KINDS[0] -- kinds past the table read row 0, as the game does
end

-- Reads and decodes every point once; an empty table when the file is missing or short.
local function poi_load()
  poi_by_zone = {}
  local ok, data = pcall(res.dat, POI_FILE)
  if not ok or not data or #data < POI_RECORDS * 0xc00 then return end
  local stride = #data // POI_RECORDS
  local need = 4 + POI_PER_RECORD * POI_SIZE
  for r = 0, POI_RECORDS - 1 do
    local raw = { data:byte(r * stride + 1, r * stride + need) }
    for i, b in ipairs(raw) do raw[i] = ((b >> 5) | (b << 3)) & 0xff end
    local rec = string.char(table.unpack(raw))
    for k = 0, POI_PER_RECORD - 1 do
      local id, kind, zone, key, bit, x, z, y = string.unpack("<I2I2I2BBi4i4i4", rec, 5 + k * POI_SIZE)
      if zone ~= 0 then
        local list = poi_by_zone[zone] or {}
        poi_by_zone[zone] = list
        list[#list + 1] = { id = id, kind = kind, key = key, bit = bit, x = x / 1000, z = z / 1000, y = y / 1000 }
      end
    end
  end
end

-- The points on the map shown: those filed under the map's sub-map key, as the game's map window picks them. A
-- client whose game.map() gives `key` (vana-client from 2026-11-26) gets the exact filter; on an older one the key
-- whose points land on this map's image wins, the map's number breaking a tie (exact where a zone has one key).
local poi_key_cache = {}
local function points_on(m)
  if not poi_by_zone then poi_load() end
  local list = poi_by_zone[m.zone]
  if not list then return {} end
  local key = m.key
  if key == nil then
    local cache_key = m.zone .. ":" .. m.number
    key = poi_key_cache[cache_key]
    if key == nil then
      local on, keys = {}, {}
      for _, p in ipairs(list) do
        if on[p.key] == nil then keys[#keys + 1] = p.key; on[p.key] = 0 end
        local px, py = game.map_pos(p.x, p.z)
        if px and px >= 0 and px < IMAGE and py >= 0 and py < IMAGE then on[p.key] = on[p.key] + 1 end
      end
      for _, k in ipairs(keys) do
        if key == nil or on[k] > on[key] or (on[k] == on[key] and k == m.number) then key = k end
      end
      poi_key_cache[cache_key] = key
    end
  end
  local here = {}
  for _, p in ipairs(list) do
    if p.key == key then here[#here + 1] = p end
  end
  return here
end

-- Whether the game shows a point as available: its bit in the kind's mask, from the last 0x063 type 6 seen; every
-- point counts as available until one has been seen.
local function available(p)
  local off = kind_of(p.kind)[4]
  local masks = storage.character.poi_masks
  if off == nil or type(masks) ~= "string" or #masks ~= 128 then return true end
  local at = off + (p.bit >> 5) * 4
  local word = tonumber(masks:sub(at * 2 + 1, at * 2 + 8), 16)
  if not word then return true end
  -- The hex keeps the bytes in order, so the little-endian word is the bytes read backwards.
  local b0, b1, b2, b3 = (word >> 24) & 0xff, (word >> 16) & 0xff, (word >> 8) & 0xff, word & 0xff
  local le = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
  return (le >> (p.bit & 31)) & 1 == 1
end

packets.on_in(0x063, function(p)
  if #p.data >= 8 + 64 and string.unpack("<I2", p.data, 5) == 6 then
    local masks = (p.data:sub(9, 8 + 64):gsub(".", function(c) return ("%02x"):format(c:byte()) end))
    -- Saved at once: storage is otherwise written only at logout, and the next session should start with it.
    if storage.character.poi_masks ~= masks then
      storage.character.poi_masks = masks
      pcall(storage.save)
    end
  end
end)

-- Wide Scan ---------------------------------------------------------------------------------------------------------
-- Read from the packets, as the client reads them (client/widescan.rs), so neither needs the entity to be in range:
--   s2c 0x0F4  one result of a list: index (+4), level (+6), kind (+7, low 3 bits: 0 a PC, 1 an NPC, 2 a monster),
--              x and z offsets from where we stood when it was asked for (+8, +0xA, i16), the name (+0xC, 16 bytes)
--   s2c 0x0F5  the tracked entity, sent at any range while tracked: x, y (height), z (+4, +8, +0xC), level (+0x10),
--              index (+0x12), state (+0x14: 1 while tracked; anything else for its index, or index 0, ends it)
--   s2c 0x0F6  the list's state (+4): 1 a list starts, 2 it has ended
--   c2s 0x0F4 asks for a list, 0x0F5 starts tracking, 0x0F6 stops it (sent by the game's menus, other mods or us)
local SCAN_LIST_START, SCAN_LIST_END, SCAN_TRACKED = 1, 2, 1
-- Within this many yalms the live entity's position is used for the tracked plus: the server updates it more often
-- than it sends 0x0F5. Past it (the server's entity range is about 50) only 0x0F5 is current.
local LIVE_RANGE = 45
-- A scan the server has not answered in this long counts as refused (it answers nothing then) and may be asked again.
local SCAN_TIMEOUT = 10
-- A track asked for (c2s 0x0F5) holds the refresh this long while the server has not confirmed it.
local TRACK_ASK_HOLD = 5
-- The scan results' dots: dimmer than the live ones, in the scan list's colours, and smaller.
local SCAN_KIND_COLOUR = { [0] = { 90, 150, 255, 150 }, [1] = { 90, 220, 110, 150 }, [2] = { 224, 48, 48, 150 } }
local SCAN_DOT = 0.8

-- The last full list (shown until the next one has ended, so a refresh never blanks the dots) and the one arriving.
local scan = {
  entries = {},       -- { index, level, kind, x, z, name } in world coordinates
  incoming = nil,     -- the list being received: { origin, rows }
  ask_origin = nil,   -- where we stood when the last c2s 0x0F4 went: { x, z }
  asked_at = nil,     -- clock() of that request, until its list ends or SCAN_TIMEOUT passes
  done_at = nil,      -- clock() of the last list's end
  held = false,       -- the refresh has been held (combat, event, tracking): scan as soon as it lets go
  warned = false,     -- told the player once that the refresh needs automation
}
-- The tracked entity: its index (nil until known), its position from 0x0F5, and when a track was last asked for.
local track = { index = nil, pos = nil, asked_at = nil }

local function scan_reset()
  scan.entries, scan.incoming, scan.ask_origin, scan.asked_at, scan.done_at = {}, nil, nil, nil, nil
  track.index, track.pos, track.asked_at = nil, nil, nil
end

local function here()
  local me = game.player()
  return me and me.pos and { x = me.pos.x, z = me.pos.z }
end

local function scan_list()
  return { origin = scan.ask_origin or here(), rows = {} }
end

local scan_hooked = pcall(function()
  packets.on_out(0x0F4, function()
    scan.ask_origin, scan.asked_at = here(), clock()
  end)
  packets.on_out(0x0F5, function()
    track.index, track.pos, track.asked_at = nil, nil, clock()
  end)
  packets.on_out(0x0F6, function()
    track.index, track.pos, track.asked_at = nil, nil, nil
  end)

  packets.on_in(0x0F6, function(p)
    if p.injected or #p.data < 8 then return end
    local state = string.unpack("<I4", p.data, 5)
    if state == SCAN_LIST_START then
      scan.incoming = scan_list()
    elseif state == SCAN_LIST_END and scan.incoming then
      scan.entries, scan.incoming = scan.incoming.rows, nil
      scan.asked_at, scan.done_at = nil, clock()
    end
  end)

  packets.on_in(0x0F4, function(p)
    if p.injected or #p.data < 0x1C then return end
    local index, level, kind, dx, dz = string.unpack("<I2BBi2i2", p.data, 5)
    -- The client drops indexes 0x900 and up (LAB_100f9510).
    if index >= 0x900 then return end
    if not scan.incoming then scan.incoming = scan_list() end
    local o = scan.incoming.origin
    if not o then return end
    local rows = scan.incoming.rows
    rows[#rows + 1] = {
      index = index, level = level, kind = kind & 7, x = o.x + dx, z = o.z + dz,
      name = p.data:sub(0xC + 1, 0xC + 16):match("^[^%z]*"),
    }
  end)

  -- As the client keeps its track (LAB_100f9560). A track already running when the mod loaded is taken up by the
  -- first position for it.
  packets.on_in(0x0F5, function(p)
    if p.injected or #p.data < 0x18 then return end
    local x, y, z = string.unpack("<fff", p.data, 5)
    local index = string.unpack("<I2", p.data, 0x12 + 1)
    local state = string.unpack("<I4", p.data, 0x14 + 1)
    if index ~= 0 and state == SCAN_TRACKED and (track.index == nil or track.index == index) then
      track.index, track.pos, track.asked_at = index, { x = x, y = y, z = z }, nil
    elseif index == 0 or index == track.index then
      track.index, track.pos = nil, nil
    end
  end)
end)

events.on("zone_change", scan_reset)

-- Where the Wide Scan plus goes: the live entity while it is near enough to be current, else the server's tracking
-- position (at any range), else the entity wherever the client last had it.
local function track_pos()
  if not settings.get("track") then return nil end
  local ok, e = pcall(game.entity_by_tag, "scan")
  if not ok then e = nil end
  if e and e.pos and (e.distance or math.huge) <= LIVE_RANGE then return e.pos end
  if track.index and track.pos then return track.pos end
  return e and e.pos
end

-- A place on screen kept within `edge` of the view's middle (cx, cy) on both axes: past it, pinned that far out in
-- its direction, on the square's border.
local function pin(sx, sy, cx, cy, edge)
  local dx, dy = sx - cx, sy - cy
  local far = math.max(math.abs(dx), math.abs(dy))
  if far > edge then return cx + dx * edge / far, cy + dy * edge / far end
  return sx, sy
end

-- Marks from other mods --------------------------------------------------------------------------------------------------
-- Another mod marks a place in the zone on both maps: mods.call("map", "mark", id, { x = , z = , colour = { r, g, b,
-- a } }) sets (or moves) the mark it names `id`, and mods.call("map", "mark", id) takes it away. Drawn as a target
-- (bright blue without a colour), pinned to the map's edge in its direction while it is out of view, as the Wide
-- Scan plus is. A mark not set again within MARK_TTL seconds goes, so one never outlives the mod that set it; a
-- zone change takes them all. Returns true when the mark was set or taken away.
local MARK_TTL = 3
local MARK_COLOUR = { 40, 170, 255, 255 }
local marks = {} -- by id: { x, z, colour, at = clock() when it was last set }

local function mark_colour(c)
  if type(c) ~= "table" then return MARK_COLOUR end
  local out = {}
  for i = 1, 4 do
    local v = c[i]
    if v == nil and i == 4 then v = 255 end
    if type(v) ~= "number" then return MARK_COLOUR end
    out[i] = math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return out
end

if mods and mods.provide then
  mods.provide("mark", function(id, spec)
    if type(id) ~= "string" or id == "" then return false end
    if spec == nil then
      marks[id] = nil
      return true
    end
    if type(spec) ~= "table" or type(spec.x) ~= "number" or type(spec.z) ~= "number" then return false end
    marks[id] = { x = spec.x, z = spec.z, colour = mark_colour(spec.colour), at = clock() }
    return true
  end)
end

events.on("zone_change", function() marks = {} end)

-- Draws the marks into pool `prefix` (prefix..1 to MARK_MAX), each the size of the target's marker on that map (`d`
-- its dot size) and pinned `edge` from the view's middle (cx, cy), in the order of their ids so a mark keeps its
-- element.
local function draw_marks(prefix, to_screen, cx, cy, edge, d)
  local ids, now = {}, clock()
  for id, m in pairs(marks) do
    if now - m.at > MARK_TTL then marks[id] = nil else ids[#ids + 1] = id end
  end
  table.sort(ids)
  for i = 1, MARK_MAX do
    local m = marks[ids[i]]
    if m then
      local sx, sy = to_screen(m)
      sx, sy = pin(sx, sy, cx, cy, edge)
      ring_at(prefix .. i, sx, sy, d * TARGET_SIZE, d, m.colour)
      if not round_dots then hud.set(prefix .. i, { colour = m.colour }) end
    else
      hud.set(prefix .. i, { visible = false })
    end
  end
end

-- Waypoints ------------------------------------------------------------------------------------------------------------
-- A route: each right click on a map adds a place to its end, and the first one goes when we come within Waypoint
-- Reach of it, so the next is always number 1. Kept per character and zone (storage.character.waypoints, by the
-- zone's id as text), each { x, z, map }: a click has no height, so a waypoint belongs to the map page it was
-- dropped on, shows only there and is reached only there.

local function waypoints()
  local all = storage.character.waypoints
  local list = type(all) == "table" and all[tostring(game.zone())]
  return type(list) == "table" and list or {}
end

-- Saved at once: storage is otherwise written only at logout or unload.
local function way_store(list)
  local all = storage.character.waypoints
  if type(all) ~= "table" then all = {} end
  all[tostring(game.zone())] = #list > 0 and list or nil
  storage.character.waypoints = all
  pcall(storage.save)
end

-- Adds a waypoint at a world place on map page `map`; false when the zone has WAY_MAX already.
local function way_add(x, z, map)
  local list = waypoints()
  if #list >= WAY_MAX then return false end
  list[#list + 1] = { x = math.floor(x * 10 + 0.5) / 10, z = math.floor(z * 10 + 0.5) / 10, map = map }
  way_store(list)
  return #list
end

-- The view each map drew last, by pool prefix, for turning a click back into a world place:
-- { cx, cy (the view's middle on screen), k (window pixels a yalm), vx, vz (the world place there), x, y, w (the
-- map's square), map (its page), stars = { { x, y, r, index } } (the stars drawn, for a click on one) }
local way_views = {}
local way_shown = {}

-- Draws the route on map m into pool `prefix` (stars prefix.."s"1.., numbers prefix.."t"1..) through to_screen, the
-- view's middle at (cx, cy). A star farther than `half` from the middle (either axis) is off the map: the next
-- waypoint is then pinned `edge` from the middle in its direction, the others are left out. `size` is the next
-- star's side; adds each to `placed` for the hover label.
local function draw_waypoints(prefix, m, to_screen, cx, cy, half, edge, size, placed)
  local n = 0
  local view = way_views[prefix]
  if view then view.stars = {} end
  for i, p in ipairs(waypoints()) do
    if i > WAY_MAX then break end
    if p.map == m.number and type(p.x) == "number" and type(p.z) == "number" then
      local sx, sy = to_screen(p)
      local dx, dy = sx - cx, sy - cy
      local far = math.max(math.abs(dx), math.abs(dy))
      local on_map = far <= half
      if not on_map and i == 1 then
        sx, sy = cx + dx * edge / far, cy + dy * edge / far
      end
      if on_map or i == 1 then
        n = n + 1
        local s = i == 1 and size or size * WAY_REST
        local line = s * WAY_NUMBER
        hud.set(prefix .. "s" .. n, {
          visible = true, x = math.max(0, sx - s / 2), y = math.max(0, sy - s / 2), w = s, h = s,
          colour = way_art and { 255, 255, 255, i == 1 and 255 or WAY_REST_ALPHA } or WAY_PLAIN,
        })
        hud.set(prefix .. "t" .. n, {
          visible = true, x = math.max(0, sx), y = math.max(0, sy - line / 2), text = tostring(i),
          size = text_size(line),
        })
        if on_map then placed[#placed + 1] = { x = sx, y = sy, name = "Waypoint " .. i } end
        if view then view.stars[#view.stars + 1] = { x = sx, y = sy, r = s / 2, index = i } end
      end
    end
  end
  for i = n + 1, way_shown[prefix] or 0 do
    hud.set(prefix .. "s" .. i, { visible = false })
    hud.set(prefix .. "t" .. i, { visible = false })
  end
  way_shown[prefix] = n
end

-- A right click on a map: on a star, that waypoint goes (the ones after it move up); anywhere else on the map, a new
-- one is added to the end of the route there.
local function way_click(prefix, e)
  local v = way_views[prefix]
  if not v then return end
  for _, s in ipairs(v.stars or {}) do
    if (e.x - s.x) ^ 2 + (e.y - s.y) ^ 2 <= s.r * s.r then
      local list = waypoints()
      table.remove(list, s.index)
      way_store(list)
      return
    end
  end
  if e.x < v.x or e.y < v.y or e.x >= v.x + v.w or e.y >= v.y + v.w then return end
  if not way_add(v.vx + (e.x - v.cx) / v.k, v.vz - (e.y - v.cy) / v.k, v.map) then
    chat.add(("Map: %d waypoints at most in a zone (//vmap way clear)."):format(WAY_MAX))
  end
end

-- The next waypoint goes once we are within Waypoint Reach of it (across the ground: it has no height), on its own
-- map page. Run every frame, map showing or not.
local function way_tick()
  local p = waypoints()[1]
  if not p then return end
  local ok, m = pcall(game.map)
  if not ok or not m or m.zone ~= game.zone() or m.number ~= p.map then return end
  local me = game.player()
  if not me or not me.pos or type(p.x) ~= "number" or type(p.z) ~= "number" then return end
  local reach = settings.get("way_reach") or 10
  if (me.pos.x - p.x) ^ 2 + (me.pos.z - p.z) ^ 2 <= reach * reach then
    local list = waypoints()
    table.remove(list, 1)
    way_store(list)
  end
end

-- The waypoint arrow: as WoW's TomTom, an arrow near the top middle of the screen pointing the way to the next
-- waypoint, turned as the camera looks (up is straight ahead on screen), green while it is ahead, yellow off to a
-- side, red behind, the distance under it. Shown only on the waypoint's own map page, as its star is.
local WA_AHEAD, WA_SIDE, WA_BEHIND = { 70, 225, 90, 255 }, { 255, 214, 64, 255 }, { 235, 60, 50, 255 }
local wa_shown = false
-- Which way the camera's right is in the world, as (fz, -fx) from its forward (fx, fz) times this: worked out from
-- where draw.to_screen puts a point to that side, so a mirrored world still turns the arrow the right way.
local wa_right = 1

local function wa_hide()
  if not wa_shown then return end
  draw_arrow("wa", nil)
  hud.set("wa_text", { visible = false })
  wa_shown = false
end

local function mix(a, b, t)
  local c = {}
  for i = 1, 4 do c[i] = math.floor(a[i] + (b[i] - a[i]) * t + 0.5) end
  return c
end

local function way_arrow(info)
  if not me_tris or settings.get("way_arrow") == false or full then return wa_hide() end
  if ui.native.interface_hidden() or (settings.get("hide_on_event") and info.event) then return wa_hide() end
  local p = waypoints()[1]
  if not p or type(p.x) ~= "number" or type(p.z) ~= "number" then return wa_hide() end
  local ok, m = pcall(game.map)
  if not ok or not m or m.zone ~= game.zone() or not info.map_grid or m.number ~= p.map then return wa_hide() end
  local me = game.player()
  if not me or not me.pos then return wa_hide() end

  -- The camera's forward across the ground; our own heading when it looks straight down or is not there.
  local fx, fz
  local cok, cam = pcall(render.camera)
  if cok and cam and cam.eye and cam.look then fx, fz = cam.look.x - cam.eye.x, cam.look.z - cam.eye.z end
  if not fx or fx * fx + fz * fz < 1e-6 then
    local h = me.heading or 0
    fx, fz = math.cos(h), -math.sin(h)
  end
  local fl = math.sqrt(fx * fx + fz * fz)
  fx, fz = fx / fl, fz / fl
  local sok, a = pcall(draw.to_screen, me.pos)
  local sok2, b = pcall(draw.to_screen, { x = me.pos.x + fz * 2, y = me.pos.y, z = me.pos.z - fx * 2 })
  if sok and sok2 and a and b and math.abs(b.x - a.x) > 2 then wa_right = b.x > a.x and 1 or -1 end

  local wx, wz = p.x - me.pos.x, p.z - me.pos.z
  local ahead = wx * fx + wz * fz
  local right = (wx * fz - wz * fx) * wa_right
  local off = math.abs(math.atan(right, ahead)) / math.pi -- 0 straight ahead, 1 straight behind
  local fill = off < 0.5 and mix(WA_AHEAD, WA_SIDE, off * 2) or mix(WA_SIDE, WA_BEHIND, (off - 0.5) * 2)

  local scr = hud.screen()
  local len = math.max(16, (settings.get("way_arrow_size") or 48) * unit())
  local x = scr.width / 2
  local y = math.max(len, scr.height * (settings.get("way_arrow_y") or 14) / 100)
  draw_arrow("wa", x, y, len, math.atan(-ahead, right), fill)
  local line = math.max(10, len * 0.32)
  local dist = math.sqrt(wx * wx + wz * wz)
  hud.set("wa_text", {
    visible = true, x = x, y = y + len * 0.75, size = text_size(line),
    text = ("%d yalms"):format(math.floor(dist + 0.5)),
  })
  wa_shown = true
end

-- The scan results' dots from slot n + 1 of the pool, inside the box; those the client has live (their own dots show)
-- and the tracked one (its plus shows) are left out. Returns the last slot used.
local function draw_scan_dots(prefix, n, max, d, to_screen, bx, by, bw, placed)
  if not settings.get("scan_dots") or #scan.entries == 0 then return n end
  local live = {}
  for _, e in ipairs(game.entities()) do
    if e.index then live[e.index] = true end
  end
  local sd = math.max(2, math.floor(d * SCAN_DOT + 0.5))
  for _, r in ipairs(scan.entries) do
    if n >= max then break end
    if not live[r.index] and r.index ~= track.index then
      local sx, sy = to_screen(r)
      if sx >= bx + d and sx <= bx + bw - d and sy >= by + d and sy <= by + bw - d then
        n = n + 1
        placed[#placed + 1] = { x = sx, y = sy, name = r.name ~= "" and ("%s (Lv.%d)"):format(r.name, r.level) or "" }
        hud.set(prefix .. n, {
          visible = true, x = sx - sd / 2, y = sy - sd / 2, w = sd, h = sd,
          colour = SCAN_KIND_COLOUR[r.kind] or SCAN_KIND_COLOUR[1],
        })
      end
    end
  end
  return n
end

-- Wide Scan Refresh: our own scan every so many seconds while a map shows the results. Held in combat, in an event,
-- while something is tracked (a new scan would end the track) and while a scan is out; once a hold lets go it scans
-- at once. It goes through the client's own Wide Scan (actions.scan), which needs automation.
local function scan_tick(visible)
  local every = settings.get("scan_every") or 0
  if not visible or not settings.get("scan_dots") or every <= 0 or not scan_hooked then return end
  local now = clock()
  local info = game.info()
  if info.in_combat or info.event or track.index ~= nil
    or (track.asked_at ~= nil and now - track.asked_at < TRACK_ASK_HOLD) then
    scan.held = true
    return
  end
  if scan.asked_at and now - scan.asked_at < SCAN_TIMEOUT then return end
  local last = math.max(scan.done_at or -math.huge, scan.asked_at or -math.huge)
  if not scan.held and now - last < every then return end
  scan.held = false
  local ok, err = pcall(actions.scan)
  -- c2s 0x0F4 sets these again when it goes; set here too, so a refused action is not retried every frame.
  scan.asked_at = now
  if ok then
    scan.ask_origin = here()
  elseif not scan.warned then
    scan.warned = true
    chat.add("Map: Wide Scan Refresh needs the automation permission (/lua grant map automation), or set it to 0: " .. tostring(err))
  end
end

-- Asking for the locked state (Map Point Requests): the request the game's map sends when it opens (c2s 0x114, no
-- body), which the server answers with the 0x063 type 6 above. The state is one bitmap for every point in every zone,
-- so once per login does; it changes only when something is unlocked, by talking to the point, so "update" asks again
-- after an event with one of these ends. With None nothing is sent.
local POI_REQUEST_DELAY, POI_UPDATE_DELAY = 3, 1 -- seconds after login, after the event
local POI_SOURCES = { "Home Point", "Survival Guide", "Waypoint", "Telepoint", "Eschan Portal", "Cavernous Maw" }

local function poi_request()
  if settings.get("poi_request") == "None" then return end
  local ok, err = pcall(packets.inject_out, 0x114, "")
  if not ok then chat.add("Map: cannot ask for the map points' state (grant packets.write, or set Map Point Requests to None): " .. tostring(err)) end
end

events.on("login", function()
  if settings.get("poi_request") ~= "None" then timer.after(POI_REQUEST_DELAY, poi_request) end
end)

-- While an event runs, whom it is with (the talking NPC, else our target); when it ends with one of the sources, ask.
local event_with
events.on("frame", function()
  if settings.get("poi_request") ~= "On Login and Update" then
    event_with = nil
    return
  end
  local info = game.info()
  if info.event then
    local ok, ev = pcall(game.event)
    local id = ok and ev and ev.text and ev.text.actor
    if not id then
      local me = game.player()
      id = me and me.target
    end
    local e = id and game.entity(id)
    if e and e.name then
      for _, source in ipairs(POI_SOURCES) do
        if e.name:find(source, 1, true) then event_with = e.name end
      end
    end
  elseif event_with then
    event_with = nil
    timer.after(POI_UPDATE_DELAY, poi_request)
  end
end)

-- An icon's size for a zoom factor (the view's magnification against the size's reference): grown gently as it
-- zooms in, shrunk more gently still as it zooms out, so they stay visible on a map zoomed far out.
local function poi_scale(zoom)
  return zoom >= 1 and zoom ^ POI_ZOOM_IN or zoom ^ POI_ZOOM_OUT
end

-- Draws the points of map m into pool `prefix` (elements prefix1..), at `size` pixels, through to_screen, inside the
-- box (bx, by, bw); adds each to `placed` for the hover label. Locked ones are dimmed and, if set, blink.
local function draw_points(prefix, layer, m, to_screen, bx, by, bw, size, placed)
  local n = 0
  if settings.get("icons") then
    local blink_on = not settings.get("icons_blink") or (clock() % POI_BLINK) < POI_BLINK_ON
    for _, p in ipairs(points_on(m)) do
      local k = kind_of(p.kind)
      local open = available(p)
      if (open or settings.get("icons_locked")) and (not k[5] or settings.get("icons_exits")) and n < POI_MAX then
        local sx, sy = to_screen(p)
        local half = size / 2
        if sx >= bx + half and sx <= bx + bw - half and sy >= by + half and sy <= by + bw - half then
          n = n + 1
          local id = prefix .. n
          -- The game's icon when chosen and extracted, else the glyph.
          local game = settings.get("icons_style") == "Game" and not game_icon_missing[k[6]]
          local path = game and ("art/game/poi_" .. k[6] .. ".png") or ("art/poi_" .. k[2] .. ".png")
          if poi_paths[id] ~= path then
            if not pcall(hud.image, id, { visible = false, layer = layer, path = path, top = prefix == "fpoi" and full_top }) then
              game_icon_missing[k[6]] = true
              game = false
              path = "art/poi_" .. k[2] .. ".png"
              hud.image(id, { visible = false, layer = layer, path = path, top = prefix == "fpoi" and full_top })
            end
            poi_paths[id] = path
          end
          local c = open and (game and WHITE or k[3]) or POI_LOCKED
          local a = open and 255 or (blink_on and POI_LOCKED_ON or POI_LOCKED_OFF)
          hud.set(id, { visible = true, x = sx - half, y = sy - half, w = size, h = size,
            colour = { c[1], c[2], c[3], a } })
          placed[#placed + 1] = { x = sx, y = sy, name = open and k[1] or (k[1] .. " (locked)") }
        end
      end
    end
  end
  for i = n + 1, poi_shown[prefix] or 0 do hud.set(prefix .. i, { visible = false }) end
  poi_shown[prefix] = n
end

hide_points = function(prefix)
  for i = 1, poi_shown[prefix] or 0 do hud.set(prefix .. i, { visible = false }) end
  poi_shown[prefix] = 0
end

-- The frame -------------------------------------------------------------------------------------------------------------

-- Window pixels per frame texel, for a map w pixels wide.
local function texel(w)
  return w / MASK
end

-- How far the frame reaches past the map on each side (its N tab and glow included).
local function frame_margin(w)
  return (TEX - MASK) / 2 * texel(w)
end

-- The visible frame: the line's outer edge, which FFXIDB lays the label against.
local function visible_frame(x, y, w)
  local out = (LINE_IN - LINE_OUT) * texel(w)
  return x - out, y - out, w + 2 * out, w + 2 * out
end

local function draw_frame(x, y, w)
  if has_art and settings.get("frame") then
    local m = frame_margin(w)
    hud.set("frame", { visible = true, x = x - m, y = y - m, w = w + 2 * m, h = w + 2 * m })
    hud.set("line", { visible = false })
  else
    local fx, fy, fw = visible_frame(x, y, w)
    hud.set("frame", { visible = false })
    hud.set("line", { visible = true, x = fx, y = fy, w = fw, h = fw, line = math.max(1, (LINE_IN - LINE_OUT) * texel(w)) })
  end
end

-- The coordinate label, as FFXIDB's VAlign / HAlign / X / Y place it: the label's box against the chosen edge of
-- the frame (here the map's edge, which the frame line covers), moved by the offset into the frame.
local function draw_coords(mx, my, mw, me)
  if not settings.get("coords") then
    hud.set("coords", { visible = false })
    return
  end
  local px, py = game.map_pos(me.pos.x, me.pos.z)
  local grid = (game.info().map_grid or ""):gsub("[()]", "")
  local text = px and ("(%d, %d) %s"):format(px, py, grid) or grid
  if text == "" then
    hud.set("coords", { visible = false })
    return
  end
  local x, y, w, h = visible_frame(mx, my, mw)
  local u = unit()
  local line = settings.get("coords_size")
  line = (line and line > 0) and line * u or mw / 12
  local size = text_size(line)

  -- The box's size and its offset from the text's x, y come from last frame's drawing; the first frame guesses.
  local b = hud.bounds("coords")
  local bw, bh = b and b.w or (#text * line * 0.55), b and b.h or line * 1.25
  local off = coords_off or { x = -4 * hud.screen().ui_scale, y = -2 * hud.screen().ui_scale }
  local ox, oy = settings.get("coords_x") * u, settings.get("coords_y") * u

  local halign, valign = settings.get("coords_halign"), settings.get("coords_valign")
  local bx = halign == "left" and x + ox
    or halign == "right" and x + w - bw - ox
    or x + (w - bw) / 2 + ox
  local by = valign == "top" and y + oy
    or valign == "center" and y + (h - bh) / 2 + oy
    or y + h - bh - oy
  -- An offset that puts it outside the frame can reach past the window's edge: keep the box inside.
  local scr = hud.screen()
  bx = math.max(0, math.min(scr.width - bw, bx))
  by = math.max(0, math.min(scr.height - bh, by))

  -- Any font name hud.text does not know is the UI's font, which "ui" asks for (nil would keep the last one).
  local font = ({ Game = "game", Regular = "regular", Bold = "bold" })[settings.get("coords_font")] or "ui"
  -- On whole pixels: hud.bounds is rounded, so from a fractional x, y the offset it gives carries that frame's
  -- rounding, which moved the next frame's label a pixel one way or the other, every frame.
  local tx, ty = math.floor(bx - off.x + 0.5), math.floor(by - off.y + 0.5)
  hud.set("coords", {
    visible = true, x = tx, y = ty, text = text, size = size, font = font,
    colour = colour_of(settings.get("coords_textcolour"), { 255, 255, 255, 255 }),
    bg = colour_of(settings.get("coords_bgcolour"), { 32, 32, 32, 160 }),
  })
  if b and b.w > 0 then coords_off = { x = b.x - (coords_tx or tx), y = b.y - (coords_ty or ty) } end
  coords_tx, coords_ty = tx, ty
end

local function update()
  local info = game.info()
  local m = map_to_show(info)
  local me = m and game.player()
  if not m or not me or not me.pos or not m.px_per_unit or m.px_per_unit <= 0 then return hide() end

  local w = side()
  local x, y
  if drag then x, y = drag.x, drag.y else x, y = place(w) end
  local sp = span()
  local ppu = m.px_per_unit

  -- The view: centred on us, but never past the image's edges (no black margins); near an edge our marker moves off
  -- the centre, as on the game's map. Map coordinates are world x * ppu and -z * ppu; the image's top left is origin.
  local half = sp / 2
  local mx = math.max(m.origin.x + half, math.min(m.origin.x + IMAGE - half, me.pos.x * ppu))
  local my = math.max(m.origin.y + half, math.min(m.origin.y + IMAGE - half, -me.pos.z * ppu))
  local view = { x = mx / ppu, z = -my / ppu }

  hud.set("map", { visible = true, x = x, y = y, w = w, h = w, span = sp, centre = view, alpha = settings.get("opacity") })
  hud.set("map_me", { visible = not me_tris, x = x, y = y, w = w, h = w, span = sp, centre = view, alpha = 0 })
  draw_frame(x, y, w)
  shown = true

  -- One yalm is ppu map pixels, one map pixel w / span window pixels; world z grows upward on the map.
  local k = ppu * w / sp
  local cx, cy = x + w / 2, y + w / 2
  local function to_screen(pos)
    return cx + (pos.x - view.x) * k, cy - (pos.z - view.z) * k
  end
  -- Our arrow; the view never leaves the image, so we are always on it.
  if me_tris then
    local ax, ay = to_screen(me.pos)
    draw_arrow("me", ax, ay, math.max(8, w / 14), me.heading or 0)
  end

  -- Dots: what the compass radar shows, in its colours, the target ringed.
  local n, ringed = 0, false
  local placed = {}
  -- Dots stay on the map, inside the frame line, as FFXIDB clips them to its frame.
  local ix, iy, iw = x, y, w

  -- Map points, under the dots: Map Point Size at the default zoom, grown with Map Scale and gently with the zoom.
  local poi_size = settings.get("icons_size") * unit() * poi_scale(SPAN_DEFAULT / sp)
  draw_points("poi", 2, m, to_screen, ix, iy, iw, poi_size, placed)
  local poi_n = #placed
  local d = math.max(3, math.floor(w / 55 + 0.5))
  if settings.get("dots") then
    local reach = (w / 2) / k * 1.5 + 10 + math.sqrt((me.pos.x - view.x) ^ 2 + (me.pos.z - view.z) ^ 2)
    local ours = our_ids(me)
    for _, e in ipairs(game.entities({ distance = reach })) do
      if e.radar and not e.me and n < MAX_DOTS then
        local sx, sy = to_screen(e.pos)
        if sx >= ix + d and sx <= ix + iw - d and sy >= iy + d and sy <= iy + iw - d then
          n = n + 1
          local colour = dot_colour(e, ours)
          placed[poi_n + n] = { x = sx, y = sy, name = e.name }
          -- The target shows as its marker alone, no dot under the cross; it stays in placed for the hover label.
          if me.target and e.id == me.target then
            hud.set("dot" .. n, { visible = false })
            ring_at("ring", sx, sy, d * TARGET_SIZE, d, colour)
            ringed = true
          else
            hud.set("dot" .. n, { visible = true, x = sx - d / 2, y = sy - d / 2, w = d, h = d, colour = colour })
          end
        end
      end
    end
  end
  -- The last Wide Scan's results, past where the live dots reach.
  n = draw_scan_dots("dot", n, MAX_DOTS, d, to_screen, ix, iy, iw, placed)
  if n > shown_dots then shown_dots = n end
  hide_dots(n + 1)
  if not ringed then hud.set("ring", { visible = false }) end

  -- The route's stars, the next one pinned on the frame line while it is out of view, as the Wide Scan plus is.
  way_views.way = { cx = cx, cy = cy, k = k, vx = view.x, vz = view.z, x = x, y = y, w = w, map = m.number }
  draw_waypoints("way", m, to_screen, cx, cy, w / 2, w / 2 + (LINE_IN - LINE_OUT) / 2 * texel(w),
    math.max(14, w / 9), placed)

  -- The name of the dot under the pointer. Drawn here rather than as each dot's tip: the dots are re-dealt every
  -- frame, which kept a tip from ever showing. The reach is generous, as FFXIDB doubles its hover radius, so a dot a
  -- few pixels wide need not be hit exactly; the nearest one within it wins.
  local mouse = input.mouse()
  local best, best_d2
  if mouse.x >= x and mouse.y >= y and mouse.x < x + w and mouse.y < y + w then
    local r = math.max(8, w / 25)
    for i = 1, #placed do
      local p = placed[i]
      local d2 = (p.x - mouse.x) ^ 2 + (p.y - mouse.y) ^ 2
      if d2 <= r * r and (not best_d2 or d2 < best_d2) then best, best_d2 = p, d2 end
    end
  end
  if best and best.name ~= "" then
    local size = text_size(w / 14)
    local lx, ly = label_place("hover", mouse.x + 14, mouse.y - 16 * hud.screen().ui_scale * size - 4, best.name, size)
    hud.set("hover", { visible = true, x = lx, y = ly, text = best.name, size = size })
  else
    hud.set("hover", { visible = false })
  end

  -- The Wide Scan target: a plus where it is; out of view, its centre on the frame line in its direction (the plus
  -- reaches past the line, as FFXIDB pins it). Followed at any range, from the server's tracking position.
  local t = track_pos()
  if t then
    local arm = math.max(4, w / 16)
    local th = math.max(2, w / 90)
    -- The middle of the frame line, just outside the map: this far from the centre.
    local sx, sy = to_screen(t)
    sx, sy = pin(sx, sy, cx, cy, w / 2 + (LINE_IN - LINE_OUT) / 2 * texel(w))
    hud.set("track_h", { visible = true, x = sx - arm, y = sy - th / 2, w = 2 * arm, h = th })
    hud.set("track_v", { visible = true, x = sx - th / 2, y = sy - arm, w = th, h = 2 * arm })
  else
    hud.set("track_h", { visible = false })
    hud.set("track_v", { visible = false })
  end
  -- Other mods' marks, pinned on the frame line as the plus is.
  draw_marks("mark", to_screen, cx, cy, w / 2 + (LINE_IN - LINE_OUT) / 2 * texel(w), d)

  draw_coords(x, y, w, me)
end

-- The full-screen map --------------------------------------------------------------------------------------------------

local function trunc(v)
  return v >= 0 and math.floor(v) or math.ceil(v)
end

-- "(x, y) L-N" for a map image pixel: FFXIDB's grid (grid.rs), 32-pixel cells from 16 pixels in, truncated toward zero.
local function grid_text(px, py)
  local col = math.max(0, math.min(25, trunc((px - 16) / 32)))
  return ("(%d, %d) %s-%d"):format(px, py, string.char(65 + col), trunc((py - 16) / 32) + 1)
end

local function full_square()
  local scr = hud.screen()
  local side = math.floor(scr.height * settings.get("full_size") + 0.5)
  return math.floor((scr.width - side) / 2 + 0.5), math.floor((scr.height - side) / 2 + 0.5), side
end

local function full_hide_dots(from)
  for i = from, full.shown_dots do hud.set("fdot" .. i, { visible = false }) end
  full.shown_dots = math.min(full.shown_dots, from - 1)
end

-- The gamepad on the full map: while the Full Map Pad Button is held (or always), the movement stick moves the view
-- and the camera stick zooms it, and the game gets neither stick nor the button
-- (input.take_sticks, which older clients lack: there the sticks stay the game's).
local pad_owned         -- the pad button whose press we took as the chord, until it comes up
local sticks_ours = false
local pad_warned = false

local function take_sticks(on)
  if on == sticks_ours then return end
  sticks_ours = on
  if input.take_sticks then pcall(input.take_sticks, on, on) end
end

local function full_pad(dt)
  local hold = settings.get("full_pad")
  local p = hold ~= "Off" and input.take_sticks and input.pad()
  local active = p and p.connected and (hold == "Always" or (pad_owned and pad_owned == PAD_BUTTONS[hold]))
    and not ui.native.menu_open() or false
  take_sticks(active)
  if not active then return end
  dt = math.min(dt, PAD_MAX_DT)
  -- The view moves the way the stick points (not the map, as a drag would): pushed up, it looks farther up the map.
  local step = PAD_PAN * full.span * dt
  full.cx = full.cx + (p.move_x or 0) * step
  full.cy = full.cy - (p.move_y or 0) * step
  full.span = full.span / PAD_ZOOM ^ ((p.cam_y or 0) * dt)
end

-- Over the windows or under them: every element of the full map, as Full Map Over Windows says. An element drawn over
-- the windows takes no pointer (the mouse filter pans and drops waypoints then, full_pointer) and has no hud.bounds,
-- so the pointer label is kept on the screen by its estimated width.
local function full_apply_top()
  local want = settings.get("full_top") ~= false
  if want == full_top then return end
  full_top = want
  local t = { top = want }
  for _, id in ipairs(FULL_FIXED) do hud.set(id, t) end
  for i = 1, FULL_MAX_DOTS do hud.set("fdot" .. i, t) end
  for i = 1, MARK_MAX do hud.set("fmark" .. i, t) end
  for id in pairs(poi_paths) do
    if id:sub(1, 4) == "fpoi" then hud.set(id, t) end
  end
end

local function full_hide()
  take_sticks(false)
  if full then full.live = false end
  for _, id in ipairs(FULL_FIXED) do hud.set(id, { visible = false }) end
  if full then full_hide_dots(1) end
  hide_points("fpoi")
end

local function full_close()
  full_hide()
  full = nil
end

-- Opens showing the whole map, at the still opacity. Where there is no map it does not open, and says so.
local function full_open()
  local ok, m = pcall(game.map)
  if not ok or not m or m.zone ~= game.zone() or not game.info().map_grid then
    chat.add("Map: no map here.")
    return
  end
  full = {
    zone = m.zone, number = m.number, cx = m.origin.x + IMAGE / 2, cy = m.origin.y + IMAGE / 2, span = IMAGE,
    alpha = settings.get("full_opacity"), moved_at = -math.huge, shown_dots = 0,
  }
  if not pad_warned and not input.take_sticks and settings.get("full_pad") ~= "Off" and input.pad
      and input.pad().connected then
    pad_warned = true
    chat.add("Map: the sticks cannot work the full map on this client (it has no input.take_sticks).")
  end
end

local function full_toggle()
  if full then full_close() else full_open() end
end

-- The view stays on the image, as the game's map does: at most the whole image, its centre never letting an edge in.
local function full_clamp(m)
  full.span = math.max(FULL_SPAN_MIN, math.min(IMAGE, full.span))
  local half = full.span / 2
  full.cx = math.max(m.origin.x + half, math.min(m.origin.x + IMAGE - half, full.cx))
  full.cy = math.max(m.origin.y + half, math.min(m.origin.y + IMAGE - half, full.cy))
end

-- The opacity moves linearly towards the still or the moving setting, the whole way between them in FULL_FADE; a
-- turn part way goes back from where it is (FFXIDB's Fade).
local function full_fade(moving, dt)
  local still, move = settings.get("full_opacity"), settings.get("full_moving_opacity")
  local target = moving and move or still
  local step = math.abs(still - move) * dt / FULL_FADE
  if step <= 0 or math.abs(target - full.alpha) <= step then
    full.alpha = target
  else
    full.alpha = full.alpha + (target > full.alpha and step or -step)
  end
end

local function full_update(info, dt)
  local ok, m = pcall(game.map)
  -- Zoning closes it (the map is gone while the next zone loads); a new map page in the same zone shows that page whole.
  if not ok or not m or m.zone ~= full.zone then return full_close() end
  if m.number ~= full.number then
    full.number, full.cx, full.cy, full.span = m.number, m.origin.x + IMAGE / 2, m.origin.y + IMAGE / 2, IMAGE
  end
  local me = game.player()
  if not me or not me.pos or not m.px_per_unit or m.px_per_unit <= 0 then return full_hide() end
  if ui.native.interface_hidden() or (settings.get("hide_on_event") and info.event) then return full_hide() end

  local ppu = m.px_per_unit
  local x, y, side = full_square()
  full_apply_top()
  full.live = true
  full_pad(dt or 0)
  full_clamp(m)

  -- Moving: our map position changed within the grace (the client does not step it every frame).
  local px, py = me.pos.x * ppu, -me.pos.z * ppu
  if full.last_x and (math.abs(px - full.last_x) > 0.01 or math.abs(py - full.last_y) > 0.01) then
    full.moved_at = clock()
  end
  full.last_x, full.last_y = px, py
  full_fade(clock() - full.moved_at < FULL_STOP_GRACE, dt or 0)

  local view = { x = full.cx / ppu, z = -full.cy / ppu }
  hud.set("full_map", { visible = true, x = x, y = y, w = side, h = side, span = full.span, centre = view, alpha = full.alpha })
  hud.set("full_me", { visible = not me_tris, x = x, y = y, w = side, h = side, span = full.span, centre = view, alpha = 0 })

  local k = ppu * side / full.span
  local mx, my = x + side / 2, y + side / 2
  local function to_screen(pos)
    return mx + (pos.x - view.x) * k, my - (pos.z - view.z) * k
  end
  -- Our arrow, while the view (which pans away from us) has us on it.
  if me_tris then
    local ax, ay = to_screen(me.pos)
    local inside = ax >= x and ax < x + side and ay >= y and ay < y + side
    draw_arrow("fme", inside and ax or nil, ay, math.max(10, side / 40), me.heading or 0)
  end

  -- Map points first, under the dots: Full Map Point Size showing the whole map, grown gently as it zooms in.
  local placed = {}
  local poi_size = settings.get("icons_full_size") * poi_scale(IMAGE / full.span) * side / 1000
  draw_points("fpoi", 21, m, to_screen, x, y, side, math.max(6, poi_size), placed)
  local poi_n = #placed

  -- Every dot the radar shows, the target ringed.
  local n, ringed = 0, false
  local d = math.max(3, math.floor(side / 220 + 0.5))
  local ours = our_ids(me)
  for _, e in ipairs(game.entities()) do
    if e.radar and not e.me and n < FULL_MAX_DOTS then
      local sx, sy = to_screen(e.pos)
      if sx >= x + d and sx <= x + side - d and sy >= y + d and sy <= y + side - d then
        n = n + 1
        local colour = dot_colour(e, ours)
        placed[poi_n + n] = { x = sx, y = sy, name = e.name }
        if me.target and e.id == me.target then
          hud.set("fdot" .. n, { visible = false })
          ring_at("full_ring", sx, sy, d * TARGET_SIZE, d, colour)
          ringed = true
        else
          hud.set("fdot" .. n, { visible = true, x = sx - d / 2, y = sy - d / 2, w = d, h = d, colour = colour })
        end
      end
    end
  end
  n = draw_scan_dots("fdot", n, FULL_MAX_DOTS, d, to_screen, x, y, side, placed)
  if n > full.shown_dots then full.shown_dots = n end
  full_hide_dots(n + 1)
  if not ringed then hud.set("full_ring", { visible = false }) end

  -- The route's stars, the next one pinned to the square's edge while it is out of view.
  local way_size = math.max(18, side / 38)
  way_views.fway = { cx = mx, cy = my, k = k, vx = view.x, vz = view.z, x = x, y = y, w = side, map = m.number }
  draw_waypoints("fway", m, to_screen, mx, my, side / 2 - way_size / 2, side / 2 - way_size / 2, way_size, placed)

  -- The Wide Scan target, pinned to the square's edge while it is out of view.
  local t = track_pos()
  if t then
    local arm, th = math.max(6, side / 40), math.max(2, side / 220)
    local sx, sy = to_screen(t)
    sx, sy = pin(sx, sy, mx, my, side / 2 - arm)
    hud.set("full_track_h", { visible = true, x = sx - arm, y = sy - th / 2, w = 2 * arm, h = th })
    hud.set("full_track_v", { visible = true, x = sx - th / 2, y = sy - arm, w = th, h = 2 * arm })
  else
    hud.set("full_track_h", { visible = false })
    hud.set("full_track_v", { visible = false })
  end
  draw_marks("fmark", to_screen, mx, my, side / 2 - d * TARGET_SIZE * TARGET_REACH / 2, d)

  -- Under the pointer: the map position and grid square, and the name of the dot it is on (the nearest within reach,
  -- which is generous, as FFXIDB doubles its hover radius). It fades out once the pointer has rested a while.
  local mouse = input.mouse()
  local p = full.pointer
  if not p then
    full.pointer = { x = mouse.x, y = mouse.y }
  elseif math.abs(mouse.x - p.x) >= POINTER_DEAD_ZONE or math.abs(mouse.y - p.y) >= POINTER_DEAD_ZONE then
    full.pointer, full.pointer_moved_at = { x = mouse.x, y = mouse.y }, clock()
  end
  local fade = 0
  if full.pointer_moved_at then
    local idle = clock() - full.pointer_moved_at
    fade = idle <= POINTER_IDLE and 1 or math.max(0, 1 - (idle - POINTER_IDLE) / POINTER_FADE)
  end
  if fade <= 0 or full.drag or mouse.x < x or mouse.y < y or mouse.x >= x + side or mouse.y >= y + side then
    hud.set("full_label", { visible = false })
    return
  end
  local ix = trunc((mouse.x - x) * full.span / side + full.cx - full.span / 2 - m.origin.x)
  local iy = trunc((mouse.y - y) * full.span / side + full.cy - full.span / 2 - m.origin.y)
  local best, best_d2
  local reach = math.max(10, side / 60)
  for i = 1, #placed do
    local p = placed[i]
    local d2 = (p.x - mouse.x) ^ 2 + (p.y - mouse.y) ^ 2
    if d2 <= reach * reach and (not best_d2 or d2 < best_d2) then best, best_d2 = p, d2 end
  end
  local text = grid_text(ix, iy)
  if best and best.name ~= "" then text = best.name .. " " .. text end
  -- The coordinate label's look (FFXIDB's overlay keeps its font and colours here): its size setting, or the UI's
  -- normal text; its colours, their alpha scaled by the fade.
  local line = settings.get("coords_size")
  local size = (line and line > 0) and text_size(line * unit()) or 1
  local fg = colour_of(settings.get("coords_textcolour"), { 255, 255, 255, 255 })
  local bg = colour_of(settings.get("coords_bgcolour"), { 32, 32, 32, 160 })
  fg[4], bg[4] = math.floor(fg[4] * fade + 0.5), math.floor(bg[4] * fade + 0.5)
  local font = ({ Game = "game", Regular = "regular", Bold = "bold" })[settings.get("coords_font")] or "ui"
  local lx, ly = label_place("full_label", mouse.x + 16, mouse.y + 20, text, size)
  hud.set("full_label", {
    visible = true, x = lx, y = ly, text = text, size = size, font = font,
    colour = fg, bg = bg, shadow = fade >= 1,
  })
end

-- A left drag pans it: the map slides with the pointer. A right click drops a waypoint, or takes away the one under it.
-- Not while the map is over the windows: the mouse filter has the pointer then (a client without `top` still sends
-- the element its presses).
hud.on("full_map", function(_, e)
  if full_top then return end
  if full and e.button == "right" and e.kind == "click" then return way_click("fway", e) end
  if not full or e.button ~= "left" then return end
  local _, _, side = full_square()
  if e.kind == "drag_start" then
    full.drag = { cx = full.cx, cy = full.cy }
  elseif full.drag and (e.kind == "drag" or e.kind == "drag_end") then
    local k = full.span / side
    full.cx, full.cy = full.drag.cx - e.dx * k, full.drag.cy - e.dy * k
    if e.kind == "drag_end" then full.drag = nil end
  end
end)

-- The pointer on a full map drawn over the windows, whose elements take none: the same two gestures from the mouse
-- filter. The press is ours anywhere on the square, whatever window is under it; a right click is the button let go
-- within CLICK_SLOP pixels of where it went down.
local CLICK_SLOP = 4
local function full_pointer(e)
  if not full then return end
  if e.kind == "move" then
    local d = full.drag
    if d and d.px then
      local _, _, side = full_square()
      local k = full.span / side
      full.cx, full.cy = d.cx - (e.x - d.px) * k, d.cy - (e.y - d.py) * k
    end
    return
  end
  if e.kind == "up" then
    if e.button == "left" then
      full.drag = nil
    elseif e.button == "right" and full.right then
      local r = full.right
      full.right = nil
      if math.abs(e.x - r.x) <= CLICK_SLOP and math.abs(e.y - r.y) <= CLICK_SLOP then way_click("fway", e) end
    end
    return
  end
  if e.kind ~= "down" or not full.live then return end
  local x, y, side = full_square()
  if e.x < x or e.y < y or e.x >= x + side or e.y >= y + side then return end
  if e.button == "left" then
    full.drag = { cx = full.cx, cy = full.cy, px = e.x, py = e.y }
    return true
  elseif e.button == "right" then
    full.right = { x = e.x, y = e.y }
    return true
  end
end

-- The full map's key, from the Full Map Key setting.
local bound_key
local function apply_full_key()
  if bound_key then pcall(binds.unset, bound_key) end
  bound_key = nil
  local key = settings.get("full_key")
  if key and key ~= "" then
    local ok, err = pcall(binds.set, key, full_toggle)
    if ok then bound_key = key else chat.add("Map: cannot bind " .. key .. ": " .. tostring(err)) end
  end
end

-- Moving and zooming ------------------------------------------------------------------------------------------------

-- A left drag moves it unless it is locked; the press is ours, so the game does not see it. A right click drops a
-- waypoint, or takes away the one under it, locked or not.
local function on_map(_, e)
  if e.button == "right" and e.kind == "click" then return way_click("way", e) end
  if e.button ~= "left" or storage.account.locked then return end
  local w = side()
  if e.kind == "drag_start" then
    local x, y = place(w)
    drag = { ox = x, oy = y, x = x, y = y }
  elseif drag and (e.kind == "drag" or e.kind == "drag_end") then
    drag.x, drag.y = clamp_on_screen(drag.ox + e.dx, drag.oy + e.dy, w)
    if e.kind == "drag_end" then
      remember(drag.x, drag.y, w)
      drag = nil
    end
  end
end
hud.on("map", on_map)

-- The wheel over it zooms: a notch is a quarter more or less map across, at most the whole image.
input.on_mouse(function(e)
  if e.kind ~= "wheel" then
    if full_top then return full_pointer(e) end
    return
  end
  if full then
    -- The full map zooms about the pointer: the map pixel under it stays put.
    local x, y, side = full_square()
    if e.x < x or e.y < y or e.x >= x + side or e.y >= y + side then return end
    local dx, dy = e.x - (x + side / 2), e.y - (y + side / 2)
    local px, py = full.cx + dx * full.span / side, full.cy + dy * full.span / side
    full.span = math.max(FULL_SPAN_MIN, math.min(IMAGE, full.span / 1.25 ^ e.delta))
    full.cx, full.cy = px - dx * full.span / side, py - dy * full.span / side
    return true
  end
  if not shown then return end
  local w = side()
  local x, y = place(w)
  if e.x < x or e.y < y or e.x >= x + w or e.y >= y + w then return end
  storage.account.span = math.max(SPAN_MIN, math.min(SPAN_MAX, span() * 1.25 ^ -e.delta))
  return true
end)

-- Escape closes the full map, after the game's own windows have had it.
input.on_key(function(e)
  if full and e.down and e.key == "escape" and not e.typing and not ui.native.menu_open() then
    full_close()
    return true
  end
end)

-- The pad's buttons while the full map shows and no game menu has the pad: the chord button (Full Map Pad Button) is
-- ours from its press to its release, and the close button (Full Map Close Button; Cancel is the button the player's
-- settings put the game's cancel on) closes the map without the game cancelling anything.
if input.on_pad then
  input.on_pad(function(e)
    if not e.down then
      if e.button == pad_owned then pad_owned = nil end
      return
    end
    if not full or not full.live or e.blocked or ui.native.menu_open() then return end
    if input.take_sticks and e.button == PAD_BUTTONS[settings.get("full_pad")] then
      pad_owned = e.button
      return true
    end
    local close = settings.get("full_pad_close")
    if close == "Cancel" then
      local map = input.pad().map
      close = map and map.cancel or "b"
    else
      close = PAD_BUTTONS[close]
    end
    if close and e.button == close then
      full_close()
      return true
    end
  end)
end

-- Commands --------------------------------------------------------------------------------------------------------------

commands.register("vmap", function(word, value)
  if word == "lock" then
    storage.account.locked = true
    chat.add("Map: locked in place.")
  elseif word == "unlock" then
    storage.account.locked = false
    chat.add("Map: a left drag moves it.")
  elseif word == "reset" then
    storage.account.pos, storage.account.span = nil, nil
    chat.add("Map: back in the top right corner, zoom reset.")
  elseif word == "full" then
    full_toggle()
    return
  elseif word == "way" then
    if value == "clear" then
      way_store({})
      chat.add("Map: waypoints cleared.")
    elseif value == "undo" then
      local list = waypoints()
      if #list == 0 then
        chat.add("Map: no waypoints here.")
      else
        table.remove(list)
        way_store(list)
        chat.add(("Map: last waypoint removed, %d left."):format(#list))
      end
    elseif value == nil or value == "here" then
      local ok, m = pcall(game.map)
      local me = game.player()
      if not ok or not m or m.zone ~= game.zone() or not me or not me.pos then
        chat.add("Map: no map here.")
      else
        local n = way_add(me.pos.x, me.pos.z, m.number)
        chat.add(n and ("Map: waypoint %d where you stand."):format(n)
          or ("Map: %d waypoints at most in a zone (//vmap way clear)."):format(WAY_MAX))
      end
    else
      chat.add("Map: //vmap way [here] | undo | clear (or right click a map: on a star to remove it).")
    end
    return
  elseif word == "zoom" and tonumber(value) then
    storage.account.span = math.max(SPAN_MIN, math.min(SPAN_MAX, tonumber(value)))
    chat.add(("Map: %d map pixels across."):format(math.floor(span() + 0.5)))
  else
    chat.add(("Map: %s, %d map pixels across, frame art %s. //vmap lock | unlock | reset | zoom <48-512> | full | way")
      :format(storage.account.locked and "locked" or "a left drag moves it", math.floor(span() + 0.5),
        has_art and "loaded" or "missing (tools/make-art.sh)"))
    return
  end
  storage.save()
end)

-- Unowned Maps: the client's all_maps switch, under which every map counts as owned, so hud.map draws the map itself
-- rather than the game's NO MAP. It is the client's, not this mod's: the game's map window opens those maps too while
-- it is on. Turned off only if we turned it on (another mod may want it); the client puts it back when we unload.
local all_maps_ours = false
local function apply_all_maps()
  local want = settings.get("all_maps")
  local ok, now = pcall(client.option, "all_maps")
  if not ok then return end -- a client without the switch
  if want and not now then
    all_maps_ours = pcall(client.set_option, "all_maps", true)
  elseif not want and all_maps_ours then
    pcall(client.set_option, "all_maps", false)
    all_maps_ours = false
  end
end

make()
apply_full_key()
apply_all_maps()
events.on("settings_changed", function(key)
  if key == "full_key" then apply_full_key() end
  if key == "all_maps" then apply_all_maps() end
end)

-- One map at a time: while the full map is open the minimap is hidden.
events.on("frame", function(dt)
  if full then
    hide()
    full_update(game.info(), dt)
  else
    update()
  end
  scan_tick(shown or (full ~= nil and full.live))
  way_tick()
  way_arrow(game.info())
end)
