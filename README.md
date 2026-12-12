# OmaIsland

A Dynamic Island style pill for the Omarchy shell. It floats just below the
top edge, idles as a small capsule showing the clock, the playing track's
pulse and title, and the active status glyphs, and expands on hover or click. When idle it tucks itself up into the edge (3px sliver) so it stays out
of the way; it slides back down on its own for takeovers, an empty desktop,
a fresh screenshot, media and a hovering cursor.

![OmaIsland expanded, showing the clock, date and status glyphs](preview.png)

![The controls card with the volume sliders and the tray apps row](preview-controls.png)

> **A maintained fork, published as OmaIsland.** Island was created by
> **Ezz El Dine Ayman ([@Fantomas175](https://github.com/Fantomas175))** — all
> credit for the original plugin and its design is theirs. This fork is
> maintained by **Kushal Meghani
> ([@KushalMeghani1644](https://github.com/KushalMeghani1644))** and carries
> the project forward with fixes and new features; see
> [the upstream repo](https://github.com/Fantomas175/omarchy-island-plugin)
> for the original. The live-lyrics page additionally borrows LRC parsing and
> candidate-scoring logic from the
> [crmne.lyrics](https://github.com/crmne/lyrics) plugin (MIT, © Carmine
> Paolino). Both are MIT-licensed; OmaIsland stays MIT.

## What this fork changes

- The notch became a floating pill with battery, Wi-Fi and Bluetooth quick
  controls. The idle pill keeps its clock, media pulse/title and status glyphs,
  but no longer shows the battery, Wi-Fi or Bluetooth icons; hovering opens the
  card, whose top-right shortcuts lead to the hidden per-service menus. While a
  track plays, a compact clock and date sit under those shortcuts so the card
  still shows the time; the seek bar uses the player's full track length.
- Clicking the battery, Wi-Fi or Bluetooth icon opens its own menu inside the
  Island, built from Omarchy's own live services: battery percentage, health,
  24-hour history and power profiles; nearby/saved Wi-Fi networks with a radio
  switch; paired and discovered Bluetooth devices with a radio switch and
  on-demand scanning. Wi-Fi and Bluetooth rows scroll, and right-clicking a row
  (or its trailing dots) opens connect/disconnect, forget, trust and settings
  actions. These menus are not part of the page carousel.
- Notification takeovers resolve a safe themed app icon, show up to two
  sender actions, open the default action from the notification text, and
  dismiss only that notification instead of clearing the whole queue.
- Auto-hide: the pill tucks into the top edge when idle and comes back for
  takeovers, the empty desktop, screenshots, media and hover.
- Plugging in the charger plays a green arrival: the battery fills, a bolt pops
  in and a light sweeps across it, with the current percentage and time to full.
  Unplugging gets a quieter "On battery" flash.
- Live lyrics: a fourth card synced to the track and on by default, looked up on LRCLIB.
- System tray apps get a row of icons on the controls card: left-click for the
  app's primary action, middle-click for its secondary action, and right-click
  for the app's own menu inside the Island.
- The controls card also mirrors the bar's widgets. Third-party plugins that
  live on the bar get a chip that opens the same panel or popup the bar widget
  opens, so replacing the bar does not strand them; the stock weather,
  world-clock and Shure MV7+ widgets get one too. Weather, the world clock and
  AI usage are also drawn natively inside the Island, so their chips and footer
  buttons open in-island menus instead of another window.
- A full launcher in the pill: Super+Space turns the Island into a search
  field for applications, Omarchy commands, files and folders, and the web.
  Results are keyboard-navigable (arrows, Tab, Enter, Escape) and launch apps,
  open paths in the default app, or open addresses and searches in the default
  browser.
- Two-finger horizontal swipes and horizontal wheel scroll turn pages.
- The pill no longer tucks away while you are using it: panels opened from
  the controls card hold it down, the hover zone extends past the bottom
  edge of the card, and losing the hover gets a 700ms grace before the tuck
  (page switches shrink the card under a parked cursor; the old 250ms folded
  it before the cursor could follow). While the card is open it also checks
  the real pointer position, so a layer-shell hover that goes stale after a
  click or a menu still folds on hover-out.

## Quick terminal

A keyboard-driven `terminal` IPC command morphs the pill into a persistent,
black, pill-styled terminal. A Bun sidecar attaches a real **PTY** to your shell
and uses `@xterm/headless` terminal emulation; ANSI / 256-color / true-color,
bold, dim, italic, underline, inverse, strikethrough, Unicode widths, scrollback,
alternate-screen/full-screen applications, and interactive input all work.

Rendering is built for typing speed: the sidecar diffs the screen, sends only
changed rows as compact rich-text runs plus background runs, and the pill draws
one `Text.RichText` line per terminal row instead of a delegate per cell. A key's
echo normally arrives in a single, sub-frame update. Output continues while
hidden; hiding does not kill.

### Your shell

The session uses `$SHELL`, falling back to `/bin/bash`. It starts in
`OMAISLAND_TERMINAL_CWD`, or your home directory. Your shell is started as an
interactive login session where applicable, so aliases, history, completion,
prompts, keybindings, shell startup files, environment and customizations are
loaded. Nothing forces `bash`, `TERM=dumb`, `NO_COLOR`, or a sanitized alias
environment. `TERM=xterm-256color`, `COLORTERM=truecolor`, `COLUMNS`, `LINES`,
`SHELL`, and `PWD` are supplied without removing existing environment.

Typical terminal commands and applications include `clear`, `echo`, `ls`,
`git`, `npm`, `vim`, `nvim`, `less`, `htop`, `ssh`, `tmux`, `claude`, `btop`,
`fzf`, and `python`. `clear` clears the terminal; `exit` ends the shell session
and closes the terminal. `Ctrl+L`, `Ctrl+C`, `Ctrl+D`, `Ctrl+Z`, `Ctrl+A`,
`Ctrl+E`, `Ctrl+U`, `Ctrl+K`, `Ctrl+W`, arrows, `Tab`, `Shift+Tab`, `Home`,
`End`, `PageUp`, `PageDown`, `Delete`, `Insert`, `F1`–`F12`, `Alt`, `Ctrl`,
and `Shift` chords are forwarded to the shell/application.

### Shortcuts inside the pill

- `Enter`: shell `Enter`
- `Ctrl+C`: interrupt current work
- `Ctrl+D`: EOF / shell exit, depending on shell state
- `Ctrl+L`: clear screen
- `Ctrl+Shift+C`: copy visible output
- `Ctrl+V` or `Ctrl+Shift+V`: paste
- `Shift+Insert`: paste
- `Ctrl+Shift+Q`: hide instantly, leaving the shell and its work running
- `Esc`: open the custom close menu
- Shell `Up` / `Down`: shell history; inside the menu, choose
- `Esc` inside the menu: stay

The bottom bar lists one-word actions for `Esc`, `Ctrl+C`, `Ctrl+Shift+C`,
`Ctrl+V`, and `Ctrl+Shift+Q`.

### `Esc` close menu

`Esc` does **not** silently kill work. A [Vercel Labs `tui`](https://github.com/vercel-labs/tui)
panel is composited over the dimmed terminal, with the shell, working
directory, running command and elapsed time, and a pill-themed list:

1. **Stay** (`s` / `Enter`) — return to the terminal.
2. **Keep running in background** (`b`) — hide the pill; shell and processes continue.
3. **Fully close (kill)** (`k`) — kill the shell/process group and stop the renderer.

`Up` / `Down` move, `Enter` chooses, `Esc` returns. Rows can also be clicked.
The panel is drawn by `tui` and arrives as the same compact row stream as the
terminal, so it costs one overlay, not a second window.

### Background sessions

A hidden session keeps working and leaves a small terminal icon in the compact
pill: dim while the shell sits at its prompt, bright and gently pulsing while a
child process is running. While background work runs, the island stays in view
instead of tucking away, so the icon is visible without hunting for it. Hover
for the command name; the same chip is on the expanded status card, and both
reopen the session on click. The sidecar polls the shell's process children only
while hidden. `exit`, shell exit, kill and `terminalKill` clear the icon.

### Hiding vs cancel vs kill

- **`terminal`**: toggle open / hide. Hiding leaves session, output and processes.
- **`terminalClose`**: hide only.
- **`terminalCancel`**: send `Ctrl+C` to interrupt current foreground work.
- **`terminalKill`**: hide, stop renderer, kill shell + tracked process group;
  other processes are untouched; explicitly detached/setsid/nohup processes may
  survive. `exit`, shell exit, `kill`, `Esc → Fully close (kill)`, and `terminalKill`
  are explicitly distinct from `Esc → Keep running in background`.
- **`terminalClear`**: clear rendered output.
- `Esc` opens confirmation; `Esc` inside confirmation cancels.

### Bun setup

Bun is used for the sidecar. `tui` runs under Bun; no Node.js is required.

```sh
cd quick-terminal
bun install
```

Dependencies: `tui@^0.4.1`, `@xterm/headless`, Bun. `OMAISLAND_BUN` can point
to a specific Bun executable; otherwise `bun`, `$HOME/.bun/bin/bun`, or `PATH`
is used. `OMAISLAND_TERMINAL_CWD` chooses working directory; otherwise home.

### Keyboard shortcut

Add to `~/.config/hypr/bindings.lua` and reload Hyprland:

```lua
o.bind("SUPER + ALT + T", "Quick terminal", "omarchy-shell io.github.kushalmeghani1644.island terminal")
o.bind("SUPER + ALT + SHIFT + T", "Kill quick terminal", "omarchy-shell io.github.kushalmeghani1644.island terminalKill")
```

`SUPER + ALT + T`, **not** `SUPER + CTRL + T`, which stock Omarchy reserves for
the theme menu. Other IPC routes are `terminalOpen`, `terminalClose`,
`terminalCancel`, `terminalClear`, `terminalState`. Check your existing bindings
before choosing another chord.

## Hidden menus

Hover the Island. Battery, Wi-Fi and Bluetooth shortcuts sit in the top-right
corner; Weather, World clock and AI usage sit in the first-card footer. Each
icon opens its own section, with one entry point per menu. Battery shows details
and power profiles; Wi-Fi lists nearby networks; Bluetooth lists devices;
Weather shows current conditions and forecast; World clock lists local and
configured zones; AI usage lists provider records. The controls card keeps only
the output, microphone and display sliders, so those controls are not repeated
there. Long lists scroll with the wheel. Right-click a Wi-Fi or Bluetooth row,
or click its trailing dots, for more: connect or disconnect, forget a saved
network or paired device, trust or untrust a Bluetooth device, and, when the
stock panel's widget is on the bar, jump to that panel. Clicking a new secured
Wi-Fi network asks for its passphrase in the card itself (with a username for
enterprise networks) and connects in place, so adding a network does not depend
on the bar's panel. The form replaces the list inside the same card, keeping the
Island's shape. A menu never times out while the pointer is on it; move the
pointer off the card to fold it, or press Escape, the close button, or the same
shortcut. The stock power, network and Bluetooth bar widgets are not needed for
these controls. Notification history remains owned by Omarchy's notification
service.

## Weather, world clock and AI usage

The first card's footer is the only place with weather, world-clock and
AI-usage shortcuts. Clicking any of them opens that menu inside the Island;
weather temperature is shown when enabled, and the AI glyph turns urgent when
any agent is at 90% of a limit. The three menus share the
battery/Wi‑Fi/Bluetooth header styling; world-clock and AI-usage lists scroll
when they outgrow the card.

- **Weather** reads `https://wttr.in/<place>?format=j1` through the bounded fetcher:
  current conditions, location, feels-like/humidity/wind/rain, today and the
  next two days. A place pinned in Omarchy's
  `~/.local/state/omarchy/settings/weather.json` (coordinates or name) is used
  instead of IP lookup, with Omarchy's units and country. It is fetched when
  the menu opens and every 30 minutes while `weather` is on. With `weather`
  off, no request is made until you open the menu; the temperature stays out of
  the pill.
- **World clock** shows local time first, then every configured `clocks` zone
  with its time, day/night mark and distance from home. With no `clocks`
  configured, it follows the Elsewhen widget already on the bar, so the menu is
  useful without duplicating the same cities in two places.
- **AI usage** reads the records Omarchy's own agents collector writes to
  `${XDG_STATE_HOME:-~/.local/state}/omarchy/agents/usage/`. Each provider shows today's tokens,
  its worst rate-limit meter and reset, or its prepaid balance/spend. It never
  starts a collector of its own.

Moving from one of these menus (or battery/Wi‑Fi/Bluetooth) to another uses the
same 350ms hand-off as the rest of the Island: the card folds back to the
compact pill, then opens the new menu.

The IPC routes are `menu weather`, `menu clocks` and `menu agents`, so they can
be bound like the other menus:

```lua
o.bind("SUPER + SHIFT + W", "Weather", "omarchy-shell io.github.kushalmeghani1644.island menu weather")
o.bind("SUPER + SHIFT + T", "World clock", "omarchy-shell io.github.kushalmeghani1644.island menu clocks")
o.bind("SUPER + SHIFT + A", "AI usage", "omarchy-shell io.github.kushalmeghani1644.island menu agents")
```

## System tray

The controls card carries a row of the running StatusNotifierItems, the same
icons the bar's tray widget reads. Left-click an icon to run the app's primary
action, middle-click for its secondary action, and right-click to open the app's
own menu inside the Island. Apps that publish no D-Bus menu, such as Windows
apps under Wine, draw their own context menu at the pointer instead. Hovering an
icon names the app. More than a dozen apps collapse into a "+N" chip; the bar's
tray drawer remains the place to pin or hide them.

![A tray app's own menu opened inside the Island](preview-tray.png)

## Other bar widgets

The controls card mirrors the rest of the bar. Any widget on the bar that can
open a panel or popup — third-party plugins included — gets a chip beside the
stock panel chips, with the plugin's own display name in the tooltip. The
Island reads the running shell's effective bar layout, so adding, moving or
removing a widget on the bar adds, moves or removes its chip.

Widgets that only display state and react to a click — the update badge,
keyboard layout and night-light schedule — have no panel to open, so they get
no chip: there is no generic way to replay a bar widget's click from outside
the bar. The Island's own status row already covers the night-light state. The
chips open widgets through the shell first and fall back to the widget's own IPC
(`show`, then `open`, then `toggle`), so popup-based widgets that do not expose
the shell's open/close/opened contract still work.

### Keyboard shortcuts

Omarchy's stock panel shortcuts can open these menus instead. Add the rebinds
to `~/.config/hypr/bindings.lua` and reload Hyprland:

```lua
o.rebind("SUPER + SPACE", "Island launcher", "omarchy-shell io.github.kushalmeghani1644.island launcher")
o.rebind("SUPER + CTRL + P", "Battery", "omarchy-shell io.github.kushalmeghani1644.island menu battery")
o.rebind("SUPER + CTRL + N", "Wi-Fi", "omarchy-shell io.github.kushalmeghani1644.island menu wifi")
o.rebind("SUPER + CTRL + B", "Bluetooth", "omarchy-shell io.github.kushalmeghani1644.island menu bluetooth")
o.bind("SUPER + CTRL + ALT + L", "Live lyrics", "omarchy-shell io.github.kushalmeghani1644.island lyrics")
```

The service-menu shortcuts open without moving the mouse. Switching between
them briefly returns to the compact pill before opening the new menu. The live
lyrics shortcut opens the lyrics card with the card transition. Live lyrics
are on by default; set `"lyrics": false` in the plugin settings to turn them
off. Escape folds a service menu away, and
pressing its shortcut again toggles it closed.

`SUPER + SPACE` replaces Omarchy's launcher: the Island widens into a search
field, and pressing it again (or Escape) closes it. The IPC commands are
`launcher` to toggle and `search <query>` to open with text already filled in.

## Launcher

Super+Space turns the Island into a launcher. It searches these sources
together:

- **Apps** from the same desktop entries the Omarchy launcher and dock use,
  ranked by name prefix, acronym and keywords. Enter launches the highlighted
  app through `uwsm-app`; terminal apps use `omarchy-launch-tui`.
- **Omarchy commands** from `omarchy commands --json`, so the command list
  follows the installed Omarchy version instead of a hard-coded list. Search a
  command name or its description and press Enter to run that Omarchy route.
  Commands with required arguments are omitted because the launcher does not
  prompt for them. Install routes open in the default terminal so interactive
  prompts and sudo can work.
- **Omarchy menus** from Omarchy's own `omarchy-menu.jsonc` tree, including
  nested Install, Remove, Setup, Appearance, Trigger, Update, Learn and System
  entries. Search a menu or option by its full path, label, alias or
  description. Menus open and navigate inside Island; submenu providers,
  translations, hardware and region conditions, checked state and disabled
  state come from Omarchy's own menu model. Actions use the action attached to
  the selected Omarchy menu item.
- **Files and folders** under your home directory, matched case-insensitively
  by name; hidden files and folders are skipped by default. Search uses `fd`
  when available and falls back to `find`, excludes caches, build directories
  and VCS metadata, and stops after two seconds. Enter opens the highlighted
  path with `xdg-open`, which uses your configured default file manager for
  folders. Type a path such as `~/Downloads/report` to search within that
  directory; typing an existing path also offers it directly to open.
- **The web.** A bare word or phrase offers a DuckDuckGo search; something that
  looks like a host (`example.com`, `localhost:3000`, `https://…`) offers the
  address itself. Both open in the default browser through
  `omarchy launch browser`.

Type to filter; `↑`/`↓`, `PageUp`/`PageDown` and `Tab`/`Shift+Tab` move the
selection, `Enter` opens it, and `Esc` closes the launcher. The footer shows the
result count and whether the file search is still running. Apps are listed
alphabetically when the field is empty. Clicking a row opens it; hovering a row
selects it.

## Install

OmaIsland needs Omarchy Quattro (the Quickshell shell). It installs as a
service plugin:

```sh
omarchy plugin add https://github.com/KushalMeghani1644/OmaIsland --enable
```

The plugin ID is `io.github.kushalmeghani1644.island`. `keepLoaded` is set, so
the plugin survives rescans; run `omarchy restart shell` once after updating to
load new code.

### Upgrading from an earlier build of this fork

Early builds of this fork reused the original's ID, `maestro.island`. This
release uses its own ID, so remove the old copy before installing:

```sh
omarchy plugin disable maestro.island
omarchy plugin remove maestro.island
```

Then install OmaIsland as above. If you kept settings under the old
`maestro.island` block in `~/.config/omarchy/shell.json`, copy them into the
new `io.github.kushalmeghani1644.island` block.

### Alongside the original Island

The original Island is a separate plugin that also uses `maestro.island`.
OmaIsland can be installed alongside it, but enable only one at a time or you
will see two pills.

## Remove

```sh
omarchy plugin disable io.github.kushalmeghani1644.island   # turn it off, keep the files
omarchy plugin remove io.github.kushalmeghani1644.island    # disable and delete the plugin folder
```

The shell's own toasts and notifications return as soon as the island is
disabled. Disabling also makes the shell drop the plugin's entry from
`shell.json`; the plugin keeps the last settings it saw in
`~/.local/state/omarchy/oma-island-settings.json` and writes them back when it
is enabled again, so lyrics, weather, clocks and opacity survive the round
trip. That cache holds nothing but those settings. `omarchy plugin remove`
deletes the plugin folder and leaves the cache behind; delete
`~/.local/state/omarchy/oma-island-settings.json` by hand if you want the
settings gone.

## Settings

The plugin reads its own entry in `~/.config/omarchy/shell.json` and follows edits to it without a restart. Disabling and re-enabling the plugin keeps these values, even though the shell removes the entry on disable.

```json
{
  "id": "io.github.kushalmeghani1644.island",
  "opacity": 0.7,
  "weather": false,
  "lyrics": true,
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
| `lyrics` | `true` | Live lyrics on a fourth card, highlighted in time with the track; tap a line to seek. On unless set to `false`. Looks each track up on `https://lrclib.net` once while it plays, using the player's track metadata. |
| `weather` | `false` | Show the current temperature in the pill. The Weather menu is always available and fetches `https://wttr.in/<place>?format=j1` on open; `<place>` is empty for IP lookup. With this on it also refreshes every 30 minutes. Your IP is visible to that service. |
| `clocks` | `[]` | Up to 3 world clocks. `tz` is an IANA timezone name. With none configured, the World clock menu follows the Elsewhen widget on the bar. |

## Dependencies

OmaIsland relies on the tools that ship with Omarchy: `omarchy` /
`omarchy-shell`, `wpctl` (PipeWire), `pactl`, `fuser`, `powerprofilesctl`, `jq`, and
the `omarchy-network-wifi`, `omarchy-bluetooth`, `omarchy-brightness-display`,
`omarchy-capture-screenrecording`, `omarchy-reminder` and `omarchy-toggle`
helpers. It uses Quickshell's Qt 6 QML modules for media, networking, Bluetooth,
UPower, PipeWire and the system tray. The launcher uses `fd` for fast file
name search when it is installed (it ships with Omarchy) and falls back to
POSIX `find`; `xdg-open` and `gtk-launch` come with the desktop. No extra
packages, binaries or services are installed.

## Privacy and network

Live lyrics are on by default, so while a track plays its metadata (title and
artist) is sent to `https://lrclib.net` for the first lookup; set
`"lyrics": false` to keep it local. Weather hits `https://wttr.in` when its
menu is opened, and every 30 minutes only while `weather` is `true`; its
temperature stays out of the pill otherwise. AI usage reads local records from
`${XDG_STATE_HOME:-~/.local/state}/omarchy/agents/usage/` and never contacts a
provider itself. The status script runs local commands only (`pactl`, `fuser`,
`omarchy ...`) to read mic, camera, recording, reminder and toggle state. Battery history is read from Omarchy's local
`~/.local/state/omarchy/battery/usage.json` file. Launcher file search runs
locally and reads only path names; a web search or typed address opens in your
default browser, so the query or address goes to DuckDuckGo (or the site you
typed). Omarchy command suggestions come from the local
`omarchy commands --json` output. Nothing is sent while the launcher is closed.

## Validation

```sh
omarchy plugin validate .
/usr/lib/qt6/bin/qmllint -I /usr/share/omarchy/shell Main.qml BatteryModel.js IslandMenus.js LauncherModel.js
node --test tests/
```

## License

MIT — © 2026 Ezz El Dine Ayman (original Island), © 2026 Kushal Meghani
(OmaIsland fork changes). See [LICENSE](LICENSE).
