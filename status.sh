#!/bin/bash
# Polled by the island: recording, reminders and world clocks (timezones passed as arguments), as key=value lines.
if omarchy-capture-screenrecording --status >/dev/null 2>&1; then echo rec=1; else echo rec=0; fi
echo "rem=$(omarchy-reminder show --json 2>/dev/null | grep -o '"count": *[0-9]*' | grep -o '[0-9]*$' | head -1)"
for z in "$@"; do echo "tz=$(TZ=$z date +%H:%M)"; done
echo "dnd=$(omarchy-shell notifications isDnd 2>/dev/null)"
echo "night=$(omarchy toggle nightlight --status 2>/dev/null | grep -o '"enabled":[a-z]*' | cut -d: -f2)"
echo "awake=$(omarchy toggle idle status 2>/dev/null | grep -o '"enabled":[a-z]*' | cut -d: -f2)"
