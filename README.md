# vana-client-map

A minimap mod for [vana-client](https://github.com/lenonk/vana-client), modelled on the FFXIDB minimap
patches ([ffxidb-minimap-patches](../ffxidb-minimap-patches)), for what the client's own minimap does not do:

- **Drag it anywhere, in the classic UI too.** The client's minimap is an edge window, fixed in its corner
  in the classic UI; this one is drawn with HUD elements, so a left drag puts it anywhere in either
  interface. The place is remembered from the nearer screen edges, so a map in the bottom right stays
  there when the window size changes.
- **Its own size and scale.** HUD sizes are window pixels, independent of the UI's scale. *Map Size*
  (pixels) times *Map Scale* sets it; *Follow UI Scale* makes it grow with the UI as well, if wanted.
  The coordinate line is sized to match the map, not the UI.

And what the FFXIDB version has:

- FFXIDB's square frame art, laid as FFXIDB lays it, from the outside in: the blue line, its light
  inner haze, and the map reaching from the line on one side to the line on the other, under the haze
  (the 248-texel frame around the 200-texel map, the line's inner edge on the map's edge). *Map Size*
  is the map's side; the frame reaches about 12 % past it. Generated from FFXIDB's
  round frame by `tools/make-art.sh` (in `art/`), which also flattens the N tab's top, a curve left
  over from the round frame; a plain line when *Frame Art* is off,
- the zone map with your marker, zoomed with the wheel over it (48 to 512 map pixels across); the view
  stops at the map image's edges, so there are no black margins, and near an edge your marker moves
  off the centre as on the game's map,
- the compass radar's dots in its colours, except monsters, which the radar has all grey: red, or
  purple when somebody outside your party and alliance has claimed one (whether a monster attacks on
  sight is not something the client is told, so every other monster is red); round as FFXIDB's, names
  on hover; your target marked with
  a circle and a plus through it, in its own dot's colour (white images from `tools/make-dots.py`,
  `art/dot.png` and `art/target.png`, tinted per dot: rounded HUD rectangles are square in the
  classic UI),
- the map position and grid square, `(x, y) F-7`, placed as FFXIDB places it (below),
- a plus at the Wide Scan target; out of view, its centre sits on the frame line in its direction.
  It follows the target anywhere in the zone: past entity range it goes by the position the server
  sends while you track (packet 0x0F5, as FFXIDB and Windower read it from the game's tracking block),
- marks from other mods: a mod calls `mods.call("map", "mark", id, { x = , z = , colour = { r, g, b, a } })` to put
  a target (bright blue without a colour) at a place in the zone on both maps, under a name of its own (`id`), and
  `mods.call("map", "mark", id)` to take it away. Out of view it is pinned to the map's edge in its direction, as
  the Wide Scan plus is. A mark not set again within 3 seconds goes, as do all of them on a zone change; at most 4
  show at once. [vana-client-widescan](https://github.com/delphyne/vana-client-widescan) marks the row under its
  list's cursor this way,
- waypoints: a route of numbered stars dropped with a right click on either map (see Use). Only the
  next one is pinned to the frame line while out of view. They are the mod's own (nothing is sent)
  and have nothing to do with the Wide Scan target,
- the last Wide Scan's results (*Wide Scan Results*), on both maps: smaller, dimmer dots, blue players,
  green NPCs, red monsters, name and level on hover, much farther out than the live dots reach. They
  show where each was at the scan, and step aside for the live dot once the client has it in range.
  *Wide Scan Refresh* (seconds; 0, the default, for off) has the map ask for a scan itself, through the client's
  own Wide Scan (permission `automation`), while a map shows. It holds in combat, during events and
  while something is tracked (a new scan would end the track), and scans again as soon as they are
  over,
- the map's points of interest, on both maps (*Map Points*): home points, telepoints, survival guides,
  waypoints, cavernous maws, zone lines and floor changes, Eschan portals, ethereal ingresses, read
  from the game's own data (file 55504, as vana-client's map window reads it), named on hover. Points
  the game shows as unavailable (an unregistered home point, an unread guide) are greyed and blink;
  that state comes from the server's reply when the game's map is opened, which the mod listens for
  (permission `packets.read`) and keeps per character, so until the game's map has been opened once
  for a character, every point shows as available. *Map Point Requests* can ask for it instead, as
  the game's map does (permission `packets.write`): `On Login` a few seconds after logging in, `On
  Login and Update` also after talking to a home point, survival guide, waypoint and the like. The
  default, `None`, never sends anything; the others send a packet the game itself sends only when
  its map opens. The icons are the game's own map
  sprites (*Map Point Style* `Game`), extracted from your game files at install (below); until they
  are, or with `Glyph`, simple glyphs stand in (`art/poi_*.png`, from `tools/make-dots.py`), white
  and tinted per kind, except the New Adventurer mark, drawn in its own yellow and green. Sizes: *Map Point Size* on the
  minimap, *Full Map Point Size* on the full map, both growing gently with the zoom (FFXIDB's curves),
- maps you do not own yet, as FFXIDB shows them (*Unowned Maps*, on by default), instead of the game's NO MAP.
  It works through the client's `all_maps` switch, which also lets the game's own map window open those maps
  while it is on; off, the mod leaves the switch alone unless it turned it on,
- hidden while the game's own map window is open, during events (cutscenes, NPC talk), and where there
  is no map (a Mog House, where the client still holds the last zone's map).

## Install

```sh
git clone git@github.com:delphyne/vana-client-map.git
cd vana-client-map
make install
```

`make install` checks the mod (Lua syntax and stray globals if `luac` is installed, and `mod.toml`'s
rules), extracts the game's own map icons from your game files (below), then links
this folder into vana-client's mods folder as `map`: `~/Library/Application Support/vana-client/mods`
on macOS, `$XDG_DATA_HOME` or `~/.local/share/vana-client/mods` on Linux (`MODS_DIR=...` overrides).
It is a link, so `git pull` updates the mod and `/lua reload map` loads it. Needs `make` and Python
3.11 or newer; the tools use the standard library only, so there is no virtualenv to set up.

Then in the client: Config → Settings → Mods, switch on **Map**, and `/lua load map` (or log in
again). Turn off the client's own Minimap on the Extras page's Maps tab, or both draw.

The game's map icons are Square Enix's art, so they are not in the repo: `make install` (or `make
icons`) extracts them into `art/game/` with `tools/extract-icons.py`, which runs vana-client's
`ui-dump` on the in-game menu files and lays the sprites the game's map uses (`menu keytops3`
516..526, the ids vana-client's map window draws) out again as PNGs. It needs vana-client and its
game data: the release build in a vana-client checkout, `../vana-client` by default
(`VANA_CLIENT_REPO=...` names another checkout, `VANA_CLIENT=...` the binary itself). Without it,
the install goes on and the mod uses its glyphs.

Other targets: `make uninstall` removes the link, `make check` runs the checks alone, `make icons`
extracts the game icons, `make dots` remakes the dot, target and glyph images, `make frame` the frame
art.

The frame art, `art/square_frame.png`, is part of the repo. It was made by `tools/make-art.sh`
(`make frame`): FFXIDB ships only a round frame; the script squares it with ffxidb-minimap-patches'
`make_square_art.py`, flattens the N tab's top and turns the translucent glow and haze into shadow.
Run it again only to remake the art (it needs a checkout of ffxidb-minimap-patches beside this one,
`FFXIDB_REPO=...` to point elsewhere, with its `out/round_frame_101.png` built).

## Use

- **Move:** drag it with the left mouse button. `//vmap lock` stops that, `//vmap unlock` allows it again.
- **Zoom:** the wheel over it, or `//vmap zoom <48-512>`.
- **Reset:** `//vmap reset` puts it back in the top right corner and resets the zoom.
- **Waypoints:** right click a spot on the minimap or the full-screen map to drop one; each further
  click adds the next stop of the route, up to 20 in a zone. Each shows as a gold star with its place
  in the order, the next one larger. The next one is pinned to the map's edge in its direction while
  it is out of view, and goes when you come within *Waypoint Reach* (`way_reach`, 10 yalms) of it; the
  rest then move up, so the next is always 1. Right click a star to remove it. `//vmap way` drops
  one where you stand, `//vmap way undo` removes the last, `//vmap way clear` removes the zone's.
  They are kept per character and zone. A click has no height, so a waypoint belongs to the map page
  it was dropped on: it shows there and is reached there (`art/way.png`, from `tools/make-dots.py`).
- **Waypoint arrow:** while the next waypoint is on the map page you are on, an arrow near the top
  middle of the screen points the way to it as the camera looks (up is straight ahead), as WoW's
  TomTom does: green ahead, yellow to a side, red behind, with the distance under it. *Waypoint
  Arrow* (`way_arrow`) turns it off; `way_arrow_size` (pixels, before Map Scale) and `way_arrow_y`
  (percent of the window's height) size and place it. It hides with the interface, in events (with
  `hide_on_event`) and while the full-screen map is open.
- **Settings** (Config → Extras → Map, or `/lua set map <key> <value>`): `on`, `size` (pixels,
  100-600), `scale` (50-300 %), `follow_ui`, `opacity`, `frame`, `dots`, `coords`, `track`,
  `scan_dots`, `scan_every` (seconds, 0-60), `way_reach`, `way_arrow`, `way_arrow_size`, `way_arrow_y`,
  `hide_on_map`, `hide_on_event`.
- **The coordinate label**, with FFXIDB's semantics: `coords_valign` (`bottom`, `top`, `center`) and
  `coords_halign` (`center`, `left`, `right`) pick the frame edge the label's box is laid against;
  `coords_x` / `coords_y` move it from there into the frame (negative: out; pixels, grown with Map
  Scale). `coords_size` (line height in pixels, 0 = with the map), `coords_font` (`UI`, `Game`,
  `Regular`, `Bold`), `coords_textcolour` and `coords_bgcolour` (`#AARRGGBB` or `#RRGGBB`). The
  colours are text settings, which the classic Extras page does not show: set them with
  `/lua set map coords_bgcolour #80000000`. To put the label under the map: `coords_y -30` with `bottom` (the offsets go from -100 to 100).

### The full-screen map

`//vmap full` opens and closes it (or a key: *Full Map Key*, e.g. `/lua set map full_key ^m`); Escape
closes it, and so does zoning. As FFXIDB's:

- a square centred on the screen, *Full Map Size* of the screen's height, opening on the whole map;
  the view stays where it is put and your marker crosses it (the minimap hides meanwhile),
- a left drag pans it, the wheel zooms about the pointer; it never shows past the map image's edges,
- *Full Map Over Windows* (on): it is drawn over the game's windows and panels, the chat log and an
  open menu included, and a press anywhere on it is the map's. Off, it is under them, as the minimap
  is, and a window over it takes the pointer there,
- two opacities, *Full Map Opacity* while you stand still and *Full Map Moving Opacity* while you move
  (100 % and 50 %), fading linearly between them over half a second; "moving" lasts 150 ms past the
  last change of your map position, as the client does not step it every frame,
- on a controller, while *Full Map Pad Button* is held (the right bumper; any button, or `Always` for
  no button, or `Off`), the movement stick moves the view the way it points (pushed right, it shows
  more of the map to the right) and the camera stick zooms it: the sticks your controller settings give to movement and the camera,
  with your dead zone. The button and the sticks are kept from the game meanwhile, so the character
  stays put and the camera still; with the button up they reach the game as usual. *Full Map Close
  Button* closes the map: `Cancel` (the default) is whichever button your settings put the game's
  cancel on, and the press is kept from the game, so it does not also drop your target. Neither is
  taken while a game menu is open or the map is hidden for an event. An XInput controller only (the
  client gives mods no other),
- every dot the radar shows, the Wide Scan results, your target ringed, the Wide Scan plus pinned to
  the edge, and the waypoints (a right click drops one, or removes the star under it),
- under the pointer, the map position and grid square under it, `(x, y) L-N`, after the name of the
  dot it is on, in the coordinate label's size, font and colours; hidden until the mouse first moves,
  it fades out over half a second once the pointer has rested five seconds (FFXIDB's timing), and a
  move of 3 pixels or more brings it straight back (smaller ones, a resting hand on a high-resolution
  window, do not count).

Position, zoom and the lock are kept per account in the mod's storage; the settings are per account too.

## Not yet (see ffxidb-minimap-patches for how the FFXIDB version does them)

- A round map: the HUD has no mask or clipping, so `hud.map` is always a rectangle.
- The full-screen map's sticks on a client without `input.take_sticks` and `input.pad()`'s mapped
  sticks and button map (added to vana-client 2026-11-26, branch `lua-pad-sticks`; not yet upstream):
  the mod says so once and leaves the sticks and the chord button to the game. The close button works
  there too, with `Cancel` meaning B.
- Which map page a point is on, in the 20 zones with points on more than one page, on a client
  without `game.map().key` (added to vana-client 2026-11-26; not yet upstream): the mod then picks the
  key whose points fall on the image shown, exact where a zone has one key. With `key` it shows
  exactly the points the game's map shows.

## Status

0.1.0, 2026-11-25, vana-client `03ec2022`, retail, classic UI.

Confirmed in game: dragging and keeping the place across reloads, Map Size and Map Scale apart from
the UI's scale, the wheel zoom, hiding while the game's map is open, the dots and the name of the one
under the pointer, the frame (matched against a screenshot of the FFXIDB build: the haze and glow are
shadow, the map darkened by half at the line), the coordinate label's offsets after the 201-value fix.

Full-screen map, confirmed: pan and zoom, the names on hover, the fade between the still and moving
opacities, Escape closing it, the pointer label's size and its fade after five seconds at rest (with
the 3-pixel dead zone). Round dots (full map at half the minimap's relative size) and the target's
crosshair in its own colour, confirmed.

Map points, confirmed: they show on both maps with their names on hover; a home point and a survival
guide turned from locked to available after talking to them with *Map Point Requests* on `On Login and
Update` (a guide registers only once its conversation has gone far enough). The game's own icons,
extracted at install, confirmed in game.

Not yet checked in game: the full map's controller buttons and sticks.

Also confirmed (2026-11-26): the zoom stopping at the map image's edges, the Wide Scan plus's centre
on the frame line, hiding during events and in a Mog House, the label's font, size and colour
settings.

The hover label is drawn by the mod rather than as each dot's `tip`: the dots are re-dealt every
frame, and a tip never showed.
