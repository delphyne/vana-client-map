# Working in this repo

- The repo root is the mod folder (`mod.toml`, `init.lua`). `make install` links it into the client's mods folder
  (`~/Library/Application Support/vana-client/mods/map`), so an edit is live after
  `/lua reload map` in game; tell the user when one is needed.
- `make check` before handing over: `luac -p init.lua` (Homebrew's Lua is 5.5, the client runs 5.4:
  avoid 5.5-only syntax) and `tools/check.py` on `mod.toml`, which enforces these: every setting's `values` and
  `options` must have the same length or the client refuses the mod. An `int` or `number` row offers at
  most 201 values ((max - min) / step + 1): beyond that the client cuts the list, and a default outside
  what is left shows as the first value (coords_x / coords_y at -300..300 showed -300..-100, 0 as -300).
- The API is vana-client's: `../vana-client/docs/modding/reference/` (our fork, delphyne/vana-client; upstream lenonk/vana-client). Its bundled
  `minimap` and `map-overlay` mods (in the mods folder) are the closest examples.
- The FFXIDB version (`../ffxidb-minimap-patches`) is the model for behaviour and settings; the README
  lists what is not possible through the API yet, and why.
- `art/square_frame.png` is committed (FFXIDB has no square frame; `tools/make-art.sh` generates
  this one). After changing the script, run it and commit the new PNG with it.
- The client logs to `~/Library/Application Support/vana-client/vana-client.log` (Lua errors included).
