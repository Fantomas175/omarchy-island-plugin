# Island

A Dynamic Island style pill for the Omarchy shell. It floats just below the
top edge, idles as a small capsule showing the clock, and expands on hover or
click. When idle it tucks itself up into the edge (3px sliver) so it stays out
of the way; it slides back down on its own for takeovers, an empty desktop,
a fresh screenshot, media and a hovering cursor.

![The Island pill expanded, showing the clock, date, status toggles](preview.png)

## Features

- Media controls (MPRIS) with seek bar and track info.
- Status toggles: do not disturb, night light, stay awake, passwordless sudo,
  screen recording, reminders.
- Mic and camera in-use indicators.
- Takeovers for notifications, volume, brightness, workspace changes and Caps Lock.
- Native controls: the second card holds working Wi-Fi and Bluetooth toggles
  (with the current connection or device name), a volume slider and a
  brightness slider, running on the same services the bar's panels use. The
  chevron on each row opens that widget's full panel for the deeper flows
  (network list, pairing, the per-app mixer); AI usage and power stay as
  chips. The brightness row appears only when the machine has a backlight.
- Optional live lyrics: a fourth card synced to the track (tap a line to seek).
- Optional world clocks and weather.

## Install

```sh
omarchy plugin add https://github.com/Fantomas175/omarchy-island-plugin --enable
```

Updating an installed copy? The island declares `keepLoaded`, so it survives
plugin rescans: run `omarchy restart shell` once after updating to load the
new code.

## Remove

```sh
omarchy plugin disable maestro.island   # turn it off, keep the files
omarchy plugin remove maestro.island    # disable and delete the plugin folder
```

The shell's own toasts and notifications return as soon as the island is
disabled. The plugin stores nothing outside `~/.config/omarchy/`. Removing it
leaves its entry in `~/.config/omarchy/shell.json` (your opacity, clocks and
weather settings); delete that entry by hand if you want it gone.

## Settings

The plugin reads its own entry in `~/.config/omarchy/shell.json` and follows edits to it without a restart:

```json
{
  "id": "maestro.island",
  "opacity": 0.7,
  "weather": false,
  "lyrics": false,
  "clocks": [
    { "label": "NYC", "tz": "America/New_York" },
    { "label": "CAI", "tz": "Africa/Cairo" }
  ]
}
```

| Key | Default | Meaning |
|-----|---------|---------|
| `opacity` | `0.7` | Pill background opacity, 0.3 to 1. Also adjustable with the Opacity slider on the pill's second card (hover the pill and swipe or click the page dots); the slider saves here. |
| `autoHide` | `true` | Tuck the pill up into the top edge when idle, leaving a 3px sliver, so it does not cover app content. It comes back on its own for a hover on the sliver, any takeover, an empty desktop (the home page has no windows to cover), a new screenshot in `~/Pictures/Screenshots` (or `OMARCHY_SCREENSHOT_DIR`), media starting and track changes. Set to `false` to keep the pill always visible. |
| `lyrics` | `false` | Live lyrics on a third card, highlighted in time with the track; tap a line to seek. Looks each track up on `https://lrclib.net` once while it plays, using the player's track metadata. |
| `weather` | `false` | Show the current temperature. Fetches `https://wttr.in/?format=%t` every 30 minutes; your IP is visible to that service. |
| `clocks` | `[]` | Up to 3 world clocks. `tz` is an IANA timezone name. |

## Privacy and network

No network access unless `weather` or `lyrics` is `true`. Weather hits
`https://wttr.in`; lyrics lookups send the current track's metadata to
`https://lrclib.net`, once per track. The status script runs local
commands only (`pactl`, `fuser`, `omarchy ...`) to read mic, camera, recording,
reminder and toggle state.

## Validation

```sh
omarchy plugin validate .
/usr/lib/qt6/bin/qmllint -I /usr/share/omarchy/shell Main.qml
```
