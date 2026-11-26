-- Map: a square minimap for vana-client that can be dragged anywhere on the screen in either interface and sized
-- apart from the UI's scale (the client's own minimap sits in an edge window, fixed in its corner in the classic UI).
-- Drawn with HUD elements only: the client's map image and marker (hud.map), FFXIDB's square frame art over it, the
-- compass radar's dots with the hovered one's name, a ring on the target, a plus at the Wide Scan target and the
-- map position, placed as FFXIDB places its coordinate label.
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

local FIXED = { "map", "ring", "track_h", "track_v", "frame", "line", "coords", "hover" }

local has_art = false -- art/square_frame.png loaded
local shown = false   -- the fixed elements are visible
local shown_dots = 0  -- dot1..dotN are visible
local drag            -- while the left button drags it: { ox, oy, x, y }
local coords_off      -- the label box's top left relative to the text's x, y, as drawn last frame
local coords_tx, coords_ty -- where the label's text was put last frame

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

-- Showing and hiding --------------------------------------------------------------------------------------------------

local function make()
  hud.map("map", { visible = false, layer = 1, me = true })
  for i = 1, MAX_DOTS do hud.rect("dot" .. i, { visible = false, layer = 2 }) end
  hud.rect("ring", { visible = false, layer = 3, line = 2, colour = { 255, 255, 255, 235 } })
  has_art = pcall(hud.image, "frame", { visible = false, layer = 5, path = FRAME_ART })
  if not has_art then hud.rect("frame", { visible = false }) end
  hud.rect("line", { visible = false, layer = 5, line = 2, colour = LINE })
  hud.rect("track_h", { visible = false, layer = 6, colour = TRACK })
  hud.rect("track_v", { visible = false, layer = 6, colour = TRACK })
  hud.text("coords", { visible = false, layer = 7, align = "left", shadow = true })
  hud.text("hover", { visible = false, layer = 8, align = "left", bg = { 0, 0, 0, 190 }, shadow = true })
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

  -- Any font name hud.text does not know is the UI's font, which "ui" asks for (nil would keep the last one).
  local font = ({ Game = "game", Regular = "regular", Bold = "bold" })[settings.get("coords_font")] or "ui"
  local tx, ty = bx - off.x, by - off.y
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
  draw_frame(x, y, w)
  shown = true

  -- One yalm is ppu map pixels, one map pixel w / span window pixels; world z grows upward on the map.
  local k = ppu * w / sp
  local cx, cy = x + w / 2, y + w / 2
  local function to_screen(pos)
    return cx + (pos.x - view.x) * k, cy - (pos.z - view.z) * k
  end

  -- Dots: what the compass radar shows, in its colours, the target ringed.
  local n, ringed = 0, false
  local placed = {}
  -- Dots stay on the map, inside the frame line, as FFXIDB clips them to its frame.
  local ix, iy, iw = x, y, w
  if settings.get("dots") then
    local d = math.max(3, math.floor(w / 55 + 0.5))
    local reach = (w / 2) / k * 1.5 + 10 + math.sqrt((me.pos.x - view.x) ^ 2 + (me.pos.z - view.z) ^ 2)
    for _, e in ipairs(game.entities({ distance = reach })) do
      if e.radar and not e.me and n < MAX_DOTS then
        local sx, sy = to_screen(e.pos)
        if sx >= ix + d and sx <= ix + iw - d and sy >= iy + d and sy <= iy + iw - d then
          n = n + 1
          local c = math.tointeger(e.radar) or 0xffffff
          hud.set("dot" .. n, {
            visible = true, x = sx - d / 2, y = sy - d / 2, w = d, h = d,
            colour = { (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff, 255 },
          })
          placed[n] = { x = sx, y = sy, name = e.name }
          if me.target and e.id == me.target then
            local r = d * 2.4
            hud.set("ring", { visible = true, x = sx - r / 2, y = sy - r / 2, w = r, h = r, line = math.max(1, d / 3) })
            ringed = true
          end
        end
      end
    end
  end
  if n > shown_dots then shown_dots = n end
  hide_dots(n + 1)
  if not ringed then hud.set("ring", { visible = false }) end

  -- The name of the dot under the pointer. Drawn here rather than as each dot's tip: the dots are re-dealt every
  -- frame, which kept a tip from ever showing. The reach is generous, as FFXIDB doubles its hover radius, so a dot a
  -- few pixels wide need not be hit exactly; the nearest one within it wins.
  local mouse = input.mouse()
  local best, best_d2
  if mouse.x >= x and mouse.y >= y and mouse.x < x + w and mouse.y < y + w then
    local r = math.max(8, w / 25)
    for i = 1, n do
      local p = placed[i]
      local d2 = (p.x - mouse.x) ^ 2 + (p.y - mouse.y) ^ 2
      if d2 <= r * r and (not best_d2 or d2 < best_d2) then best, best_d2 = p, d2 end
    end
  end
  if best and best.name ~= "" then
    local size = text_size(w / 14)
    hud.set("hover", {
      visible = true, x = mouse.x + 14, y = mouse.y - 16 * hud.screen().ui_scale * size - 4, text = best.name, size = size,
    })
  else
    hud.set("hover", { visible = false })
  end

  -- The Wide Scan target: a plus where it is; out of view, its centre on the frame line in its direction (the plus
  -- reaches past the line, as FFXIDB pins it).
  local t
  if settings.get("track") then
    local ok_t, e = pcall(game.entity_by_tag, "scan")
    if ok_t then t = e end
  end
  if t then
    local arm = math.max(4, w / 16)
    local th = math.max(2, w / 90)
    local sx, sy = to_screen(t.pos)
    local dx, dy = sx - cx, sy - cy
    -- The middle of the frame line, just outside the map: this far from the centre.
    local edge = w / 2 + (LINE_IN - LINE_OUT) / 2 * texel(w)
    local far = math.max(math.abs(dx), math.abs(dy))
    if far > edge then
      sx, sy = cx + dx * edge / far, cy + dy * edge / far
    end
    hud.set("track_h", { visible = true, x = sx - arm, y = sy - th / 2, w = 2 * arm, h = th })
    hud.set("track_v", { visible = true, x = sx - th / 2, y = sy - arm, w = th, h = 2 * arm })
  else
    hud.set("track_h", { visible = false })
    hud.set("track_v", { visible = false })
  end

  draw_coords(x, y, w, me)
end

-- Moving and zooming ------------------------------------------------------------------------------------------------

-- A left drag moves it unless it is locked; the press is ours, so the game does not see it.
local function on_map(_, e)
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
  if e.kind ~= "wheel" or not shown then return end
  local w = side()
  local x, y = place(w)
  if e.x < x or e.y < y or e.x >= x + w or e.y >= y + w then return end
  storage.account.span = math.max(SPAN_MIN, math.min(SPAN_MAX, span() * 1.25 ^ -e.delta))
  return true
end)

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
  elseif word == "shot" then
    -- The next frame with the interface, as a PNG in the game folder's screenshots/map (the game's own shutter only
    -- works with the interface hidden, which hides the minimap too).
    local name = client.screenshot("map/" .. os.date("%Y%m%d-%H%M%S"))
    chat.add("Map: screenshot " .. name .. " (FINAL FANTASY XI/screenshots).")
    return
  elseif word == "zoom" and tonumber(value) then
    storage.account.span = math.max(SPAN_MIN, math.min(SPAN_MAX, tonumber(value)))
    chat.add(("Map: %d map pixels across."):format(math.floor(span() + 0.5)))
  else
    chat.add(("Map: %s, %d map pixels across, frame art %s. //vmap lock | unlock | reset | zoom <48-512> | shot")
      :format(storage.account.locked and "locked" or "a left drag moves it", math.floor(span() + 0.5),
        has_art and "loaded" or "missing (tools/make-art.sh)"))
    return
  end
  storage.save()
end)

make()
events.on("frame", update)
