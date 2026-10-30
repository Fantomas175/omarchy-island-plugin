# Island

A Dynamic Island style notch for the Omarchy shell. It idles as a small pill
showing the clock and expands on hover or click.

![The Island notch expanded, showing the clock, date, status toggles](preview.png)

## Features

- Media controls (MPRIS) with seek bar and track info.
- Status toggles: do not disturb, night light, stay awake, passwordless sudo,
  screen recording, reminders.
- Mic and camera in-use indicators.
- Takeovers for notifications, volume, brightness, workspace changes and Caps Lock.
- Optional world clocks and weather.

## Install

```sh
omarchy plugin add https://github.com/Fantomas175/omarchy-island-plugin --enable
```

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
  "clocks": [
    { "label": "NYC", "tz": "America/New_York" },
    { "label": "CAI", "tz": "Africa/Cairo" }
  ]
}
```

| Key | Default | Meaning |
|-----|---------|---------|
| `opacity` | `0.7` | Notch background opacity, 0.3 to 1. Also adjustable with the Opacity slider on the notch's second card (hover the notch and swipe or click the page dots); the slider saves here. |
| `weather` | `false` | Show the current temperature. Fetches `https://wttr.in/?format=%t` every 30 minutes; your IP is visible to that service. |
| `clocks` | `[]` | Up to 3 world clocks. `tz` is an IANA timezone name. |

## Privacy and network

No network access unless `weather` is `true`. The status script runs local
commands only (`pactl`, `fuser`, `omarchy ...`) to read mic, camera, recording,
reminder and toggle state.

## Validation

```sh
omarchy plugin validate .
/usr/lib/qt6/bin/qmllint -I /usr/share/omarchy/shell Main.qml
```
