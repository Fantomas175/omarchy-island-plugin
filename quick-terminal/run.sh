#!/bin/sh
# Find Bun even when the desktop shell's PATH does not include ~/.bun/bin.
if [ -n "${OMAISLAND_BUN:-}" ]; then
  BUN=$OMAISLAND_BUN
elif command -v bun >/dev/null 2>&1; then
  BUN=bun
elif [ -x "$HOME/.bun/bin/bun" ]; then
  BUN="$HOME/.bun/bin/bun"
else
  echo "OmaIsland quick terminal needs Bun; set OMAISLAND_BUN to its executable." >&2
  exit 127
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "$BUN" "$script_dir/app.ts"
