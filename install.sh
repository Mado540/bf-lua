#!/bin/sh
# bf-lua installer — downloads the BF-Tools scripts into an EdgeTX SD card root.
#
# Usage:
#   ./install.sh              -> scans for the SD card and asks (menu if several)
#   ./install.sh /path/to/sdcard
# or directly from GitHub:
#   curl -fsSL https://raw.githubusercontent.com/Mado540/bf-lua/main/install.sh \
#     | sh -s -- /path/to/sdcard
#
# Env: BF_LUA_BASE overrides the raw source URL (for testing / forks).
#      BF_LUA_SCAN_DIRS overrides the mount globs scanned when no path is given.
set -eu

BASE="${BF_LUA_BASE:-https://raw.githubusercontent.com/Mado540/bf-lua/main}"
U="$(id -un 2>/dev/null || echo user)"

read_ans() {
  # read a line from the terminal; fall back to stdin when there is no tty
  if (exec </dev/tty) 2>/dev/null; then
    IFS= read -r ans < /dev/tty || ans=""
  else
    IFS= read -r ans || ans=""
  fi
}

DEST=""
if [ $# -ge 1 ]; then
  DEST="$1"
else
  SCAN_DIRS="${BF_LUA_SCAN_DIRS:-/media/$U/* /run/media/$U/* /media/* /Volumes/* /mnt/*}"
  CANDS=""
  for d in $SCAN_DIRS; do
    [ -d "$d" ] || continue
    [ -w "$d" ] || continue
    CANDS="$CANDS$d
"
  done
  if [ -z "$CANDS" ]; then
    echo "no SD card found (looked in: $SCAN_DIRS)" >&2
    echo "plug the radio in via USB (or insert the SD card) and retry," >&2
    echo "or pass the path directly: $0 /path/to/sdcard" >&2
    exit 1
  fi
  COUNT="$(printf '%s' "$CANDS" | grep -c .)"
  if [ "$COUNT" -eq 1 ]; then
    DEST="$(printf '%s' "$CANDS" | sed -n 1p)"
    echo "SD card: $DEST"
  else
    echo "Select SD card:"
    i=0
    printf '%s' "$CANDS" | while IFS= read -r d; do
      i=$((i + 1))
      if [ -d "$d/SCRIPTS" ] || [ -d "$d/RADIO" ]; then
        echo "  $i) $d  (EdgeTX)"
      else
        echo "  $i) $d"
      fi
    done
    printf 'Number or path [1-%s]: ' "$COUNT"
    read_ans
    case "$ans" in
      ''|*[!0-9]*)
        if [ -n "$ans" ] && [ -d "$ans" ]; then
          DEST="$ans"
        else
          echo "aborted: no valid selection" >&2
          exit 1
        fi
        ;;
      *)
        DEST="$(printf '%s' "$CANDS" | sed -n "${ans}p")"
        if [ -z "$DEST" ]; then
          echo "aborted: no such number" >&2
          exit 1
        fi
        ;;
    esac
  fi
fi

if [ ! -d "$DEST" ]; then
  echo "not a directory: $DEST" >&2
  exit 1
fi
if [ ! -d "$DEST/SCRIPTS" ] && [ ! -d "$DEST/RADIO" ]; then
  echo "note: $DEST does not look like an EdgeTX SD card (no SCRIPTS/, no RADIO/)"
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
