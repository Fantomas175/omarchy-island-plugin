# Island (maintained fork)

A Dynamic Island style pill for the Omarchy shell. It floats just below the
top edge, idles as a small capsule showing the clock, and expands on hover or
click. When idle it tucks itself up into the edge (3px sliver) so it stays out
of the way; it slides back down on its own for takeovers, an empty desktop,
a fresh screenshot, media and a hovering cursor.

![The Island pill expanded, showing the clock, date, status toggles](preview.png)

> **A maintained fork.** Island was created by **Ezz El Dine Ayman
> ([@Fantomas175](https://github.com/Fantomas175))** — all credit for the
> original plugin and its design is theirs. This fork carries the project
> forward with fixes and new features while the original repository was not
> accepting changes; see
> [the upstream repo](https://github.com/Fantomas175/omarchy-island-plugin)
> for the original. The live-lyrics page additionally borrows LRC parsing and
> candidate-scoring logic from the
> [crmne.lyrics](https://github.com/crmne/lyrics) plugin (MIT, © Carmine
> Paolino). Both are MIT-licensed; this fork stays MIT.

## What this fork changes

- The notch became a floating pill with panel controls: native Wi-Fi,
  Bluetooth, volume and brightness rows, plus chevrons that open the bar's
  own panels without touching the bar.
- Auto-hide: the pill tucks into the top edge when idle and comes back for
  takeovers, the empty desktop, screenshots, media and hover.
- Live lyrics: a fourth card synced to the track, looked up on LRCLIB.
- Two-finger horizontal swipes and horizontal wheel scroll turn pages.
- The pill no longer tucks away while you are using it: panels opened from
  the controls card hold it down, the hover zone extends past the bottom
  edge of the card, and losing the hover gets a 700ms grace before the tuck
  (page switches shrink the card under a parked cursor; the old 250ms folded
  it before the cursor could follow).

## Install

```sh
omarchy plugin add https://github.com/KushalMeghani1644/omarchy-island-plugin --enable
```

Updating an installed copy? The island declares `keepLoaded`, so it survives
plugin rescans: run `omarchy restart shell` once after updating to load the
new code.

Coming from the original plugin? It installs under the same id
(`maestro.island`), so the fork replaces an existing install and keeps your
settings. Point an installed copy at this fork by editing its remote:

```sh
cd ~/.config/omarchy/plugins/maestro.island
git remote set-url origin https://github.com/KushalMeghani1644/omarchy-island-plugin.git
omarchy plugin update maestro.island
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
| `autoHide` | `true` | Tuck the pill up into the top edge when idle, leaving a 3px sliver, so it does not cover app content. It comes back on its own for a hover on the sliver, any takeover, an empty desktop (the home page has no windows to cover), a new screenshot in `~/Pictures/Screenshots` (or `OMARCHY_SCREENSHOT_DIR`), media starting and track changes. It stays down while you are using it: a panel opened from the controls card holds it open, and a lost hover gets a 700ms grace before the tuck. Set to `false` to keep the pill always visible. |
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

## License

MIT — © 2026 Ezz El Dine Ayman (original plugin), with fork changes by
[@KushalMeghani1644](https://github.com/KushalMeghani1644). See [LICENSE](LICENSE).
