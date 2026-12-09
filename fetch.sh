#!/bin/bash
# Hard-capped HTTP fetch for the island's remote lookups.
# Usage: fetch.sh <max-bytes> <url> [curl args...]
# Prints the response body only when it fits within <max-bytes>. Oversized
# responses are discarded without printing anything, so callers never parse
# data the shell has buffered past the budget.
set -uo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: fetch.sh <max-bytes> <url> [curl args...]" >&2
  exit 2
fi

max=$1
url=$2
shift 2

# Read one byte past the budget so a response can be identified as oversized
# instead of being silently truncated. --max-filesize aborts curl once the
# response reaches the cap (curl 8.4+ also aborts unknown-length transfers),
# and head -c keeps the pipe bounded even when curl would keep streaming.
limit=$((max + 1))
body=$(curl -fsS --max-time 10 --max-filesize "$limit" "$@" -- "$url" | head -c "$limit")
status=$?

# curl failing (including its size exit, 63) means the body is incomplete.
[ "$status" -eq 0 ] || exit "$status"
[ "$(printf '%s' "$body" | wc -c)" -le "$max" ] || exit 63

printf '%s' "$body"
