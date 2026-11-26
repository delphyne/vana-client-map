# vana-client-map: the minimap mod for vana-client.
#
#   make install      check the mod, then link this folder into vana-client's mods folder as "map"
#   make uninstall    remove that link
#   make check        Lua syntax (with luac, if installed) and mod.toml's rules (tools/check.py)
#   make icons        extract the game's own map icons from your game files into art/game/ (needs vana-client)
#   make dots         remake art/dot.png, art/target.png and the art/poi_*.png glyphs (tools/make-dots.py)
#   make frame        remake art/square_frame.png from FFXIDB's round frame (needs ffxidb-minimap-patches)
#
# The art is committed, so a fresh clone needs only `make install`. The Python tools use the standard library only:
# no virtualenv or packages, just python3 (3.11 or newer for the manifest check).
#
# MODS_DIR overrides where the client keeps its mods; MOD_NAME the link's name, which is the mod's id (/lua load map).

MOD_NAME ?= map
PYTHON ?= python3
LUAC ?= luac
FFXIDB_REPO ?= $(CURDIR)/../ffxidb-minimap-patches
# vana-client, for `make icons` (its ui-dump reads your game files): on PATH, where it installs itself on Linux, or a
# build in a vana-client checkout beside this one (~/scm/github/lenonk/vana-client next to ~/scm/github/<you>/...).
VANA_CLIENT ?= $(firstword $(shell command -v vana-client 2>/dev/null) \
  $(wildcard $(HOME)/.local/share/vana-client/vana-client) \
  $(wildcard $(CURDIR)/../../lenonk/vana-client/target/release/vana-client))

# vana-client's data folder (dirs::data_dir): macOS ~/Library/Application Support, Linux $XDG_DATA_HOME or
# ~/.local/share; its mods are in vana-client/mods there.
UNAME := $(shell uname -s)
ifeq ($(UNAME),Darwin)
  DATA_DIR := $(HOME)/Library/Application Support
else
  DATA_DIR := $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(HOME)/.local/share)
endif
MODS_DIR ?= $(DATA_DIR)/vana-client/mods
LINK = $(MODS_DIR)/$(MOD_NAME)

.DEFAULT_GOAL := help
.PHONY: help install uninstall check check-python icons dots frame

help:
	@echo "make install     check the mod, then link it into $(MODS_DIR) as '$(MOD_NAME)'"
	@echo "make uninstall   remove that link"
	@echo "make check       Lua syntax and mod.toml's rules"
	@echo "make icons       extract the game's map icons into art/game/ (vana-client: $(if $(VANA_CLIENT),$(VANA_CLIENT),not found, set VANA_CLIENT=...))"
	@echo "make dots        remake the dot, target and glyph images"
	@echo "make frame       remake art/square_frame.png (needs $(FFXIDB_REPO))"

check-python:
	@command -v $(PYTHON) >/dev/null || { echo "$(PYTHON) not found: install Python 3.11 or newer" >&2; exit 1; }
	@$(PYTHON) -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else "Python 3.11 or newer is needed (tomllib); found " + sys.version.split()[0])'

check: check-python
	@if command -v $(LUAC) >/dev/null; then \
	  $(LUAC) -p init.lua && echo "init.lua: Lua syntax ok" && tools/check-globals.sh $(LUAC); \
	else \
	  echo "init.lua: $(LUAC) not found, Lua syntax not checked (Homebrew: brew install lua)"; \
	fi
	@$(PYTHON) -I tools/check.py mod.toml

# A link, not a copy: `git pull` here updates the mod, and /lua reload $(MOD_NAME) loads it. An existing link is
# repointed; anything else under that name is left alone.
install: check
	@if [ -n "$(VANA_CLIENT)" ] && [ -x "$(VANA_CLIENT)" ]; then \
	  $(MAKE) --no-print-directory icons || echo "Game icons not extracted (see above); the mod uses its glyphs until they are."; \
	else \
	  echo "vana-client not found: game icons not extracted, the mod uses its glyphs. Later: make icons VANA_CLIENT=/path/to/vana-client"; \
	fi
	@mkdir -p "$(MODS_DIR)"
	@if [ -L "$(LINK)" ]; then \
	  ln -sfn "$(CURDIR)" "$(LINK)" && echo "relinked $(LINK) -> $(CURDIR)"; \
	elif [ -e "$(LINK)" ]; then \
	  echo "$(LINK) exists and is not a link: move it away first, or install under another name: make install MOD_NAME=..." >&2; exit 1; \
	else \
	  ln -s "$(CURDIR)" "$(LINK)" && echo "linked $(LINK) -> $(CURDIR)"; \
	fi
	@echo "In the client: Config > Settings > Mods, switch on Map, then /lua load $(MOD_NAME) (or log in again)."
	@echo "Turn off the client's own Minimap (Extras, Maps tab), or both draw."

uninstall:
	@if [ -L "$(LINK)" ] && [ "$$(readlink "$(LINK)")" = "$(CURDIR)" ]; then \
	  rm "$(LINK)" && echo "removed $(LINK)"; \
	elif [ -e "$(LINK)" ] || [ -L "$(LINK)" ]; then \
	  echo "$(LINK) is not a link to this folder; left alone" >&2; exit 1; \
	else \
	  echo "$(LINK) is not installed"; \
	fi

# The game's own map icons, from your game files (Square Enix's art: art/game/ is not committed).
icons: check-python
	@[ -n "$(VANA_CLIENT)" ] && [ -x "$(VANA_CLIENT)" ] || { echo "vana-client not found: make icons VANA_CLIENT=/path/to/vana-client" >&2; exit 1; }
	@$(PYTHON) -I tools/extract-icons.py "$(VANA_CLIENT)" art/game

dots: check-python
	@$(PYTHON) -I tools/make-dots.py art

frame: check-python
	@FFXIDB_REPO="$(FFXIDB_REPO)" tools/make-art.sh
