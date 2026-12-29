#!/bin/sh
# bf-lua installer — downloads the BF-Tools scripts into an EdgeTX SD card root.
#
# Usage:
#   ./install.sh /path/to/sdcard
# or directly from GitHub:
#   curl -fsSL https://raw.githubusercontent.com/Mado540/bf-lua/main/install.sh \
#     | sh -s -- /path/to/sdcard
#
# Env: BF_LUA_BASE overrides the raw source URL (for testing / forks).
set -eu

BASE="${BF_LUA_BASE:-https://raw.githubusercontent.com/Mado540/bf-lua/main}"

if [ $# -lt 1 ]; then
  echo "usage: $0 /path/to/sdcard" >&2
  exit 2
fi

DEST="$1"
if [ ! -d "$DEST" ]; then
  echo "not a directory: $DEST" >&2
  exit 1
fi
TOOLS="$DEST/SCRIPTS/TOOLS"

get() {
  mkdir -p "$(dirname "$2")"
  curl -fsSL "$BASE/$1" -o "$2"
}

# src:dest pairs (repo folder is wtshtf/, SD folder is WTSHTF/)
FILES="bf_tools.lua:bf_tools.lua \
BFTOOLS/bf_probe.lua:BFTOOLS/bf_probe.lua \
BFTOOLS/bf_modes.lua:BFTOOLS/bf_modes.lua \
wtshtf/bf_blackbox.lua:WTSHTF/bf_blackbox.lua \
wtshtf/bf_idle.lua:WTSHTF/bf_idle.lua"
for pair in $FILES; do
  src=${pair%%:*}
  dst=${pair#*:}
  get "$src" "$TOOLS/$dst"
  echo "installed SCRIPTS/TOOLS/$dst"
done

# remove the old top-level layout (they would show up as extra Tools entries)
for old in bf_probe.lua bf_modes.lua wtshtf.lua; do
  if [ -f "$TOOLS/$old" ]; then
    rm -f "$TOOLS/$old"
    echo "removed old SCRIPTS/TOOLS/$old"
  fi
done

echo "done. On the radio: SYS -> Tools -> BF-Tools"
