#!/bin/bash
# Local status probe for the island's status row. Prints key=value lines.
# Called every 30s with the configured world-clock timezones as arguments.
if omarchy-capture-screenrecording --status >/dev/null 2>&1; then echo rec=1; else echo rec=0; fi
rem=$(omarchy-reminder show --json 2>/dev/null | sed -n 's/.*"count"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1)
echo "rem=${rem:-0}"
dnd=$(omarchy-shell notifications isDnd 2>/dev/null)
echo "dnd=${dnd:-off}"
night=$(omarchy toggle nightlight --status 2>/dev/null | sed -n 's/.*"enabled"[[:space:]]*:[[:space:]]*\([a-z][a-z]*\).*/\1/p')
echo "night=${night:-false}"
awake=$(omarchy toggle idle status 2>/dev/null | sed -n 's/.*"enabled"[[:space:]]*:[[:space:]]*\([a-z][a-z]*\).*/\1/p')
echo "awake=${awake:-false}"
for zone in "$@"; do
  printf 'tz=%s|%s\n' "$(TZ=$zone date +%H:%M)" "$(TZ=$zone date +%z)"
done
