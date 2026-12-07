import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Bluetooth
import Quickshell.Networking
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import Quickshell.Services.UPower
import Quickshell.Services.SystemTray
import qs.Commons
import qs.Commons as Commons
import qs.Ui as Ui
import "BatteryModel.js" as BatteryModel
import "Lyrics.js" as Lyrics

// A Dynamic Island for the top of the bar: a floating pill that hangs just
// below the screen edge, idles as a clock and takes over for notifications,
// volume, brightness, workspace switches and caps lock. Hover for media,
// status, quick launch and a system glance; scroll on it for volume.
Item {
  id: root
  property var shell: null
  property var manifest: null
  property var settings: ({})

  // The shell hands service plugins no settings, so read this plugin's entry from
  // shell.json directly and follow edits to it.
  readonly property string pluginId: manifest && manifest.id ? manifest.id : "io.github.kushalmeghani1644.island"
  FileView {
    id: configFile
    path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omarchy/shell.json"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      try {
        var cfg = JSON.parse(text())
        var list = cfg && Array.isArray(cfg.plugins) ? cfg.plugins : []
        root.settings = ({})
        for (var i = 0; i < list.length; i++)
          if (list[i] && list[i].id === root.pluginId) { root.settings = list[i]; break }
        // Which widgets are placed on the bar: a panel chip only makes sense
        // when the widget that owns the panel is actually up there.
        var ids = ({})
        var layout = cfg && cfg.bar && cfg.bar.layout ? cfg.bar.layout : null
        if (layout) for (var section in layout) {
          var entries = layout[section]
          if (!Array.isArray(entries)) continue
          for (var j = 0; j < entries.length; j++) {
            var entry = entries[j]
            var eid = entry && typeof entry === "object" ? entry.id : entry
            if (typeof eid === "string" && eid !== "") ids[eid] = true
          }
        }
        root.barWidgetIds = ids
      } catch (e) { /* keep the last good settings while the file is mid-write */ }
    }
  }
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Theme. The pill itself stays black; everything on it follows the theme.
  // The pill is black whatever the theme, so theme text colours are lifted to a minimum
  // lightness to stay readable on it (a muted grey or a light theme's dark text would vanish).
  function lift(c, minL) { return Qt.hsla(c.hslHue, c.hslSaturation, Math.max(c.hslLightness, minL), 1) }
  readonly property color fg: lift(Commons.Color.foreground, 0.88)
  readonly property color dim: lift(Commons.Color.muted, 0.7)
  readonly property color accent: lift(Commons.Color.accent, 0.62)
  readonly property color urgent: Commons.Color.urgent
  readonly property color orange: "#ff9f0a"
  readonly property color green: "#30d158"
  // Pill transparency, 0 (invisible) to 1 (solid). Adjust it with the slider on the second
  // card, or set "opacity" in this plugin's settings. dragOpacity follows the slider while held.
  property real dragOpacity: -1
  readonly property real bodyOpacity: dragOpacity >= 0 ? dragOpacity
    : (settings && settings.opacity !== undefined ? Math.max(0.3, Math.min(1, Number(settings.opacity))) : 0.7)
  function saveOpacity(v) {
    var entry = { id: pluginId }
    // Merge the entry as it is on disk, not just the copy this service loaded
    // at startup: the slider only owns "opacity" and must not drop lyrics,
    // weather or clocks if it is used before the config has been read.
    var merged = false
    try {
      var cfg = JSON.parse(configFile.text())
      var list = cfg && Array.isArray(cfg.plugins) ? cfg.plugins : []
      for (var i = 0; i < list.length; i++) {
        if (!list[i] || list[i].id !== pluginId) continue
        for (var k in list[i]) if (k !== "id") entry[k] = list[i][k]
        merged = true
        break
      }
    } catch (e) { /* fall back to the in-memory copy */ }
    if (!merged) for (var k2 in settings) if (k2 !== "id") entry[k2] = settings[k2]
    entry.opacity = Math.round(v * 100) / 100
    settings = entry
    dragOpacity = -1
    if (shell && typeof shell.updateEntryInline === "function") shell.updateEntryInline(entry.id, entry)
  }
  readonly property color bodyColor: Qt.rgba(0, 0, 0, bodyOpacity)
  readonly property color chip: Qt.rgba(fg.r, fg.g, fg.b, 0.12)

  // ---- Media
  readonly property var player: pickPlayer()
  readonly property bool hasMedia: player !== null && (player.trackTitle || player.trackArtist)
  readonly property bool playing: player !== null && player.isPlaying

  function pickPlayer() {
    var list = Mpris.players ? Mpris.players.values : []
    var fallback = null
    for (var i = 0; i < list.length; i++) {
      if (list[i].isPlaying) return list[i]
      if (!fallback) fallback = list[i]
    }
    return fallback
  }

  // Seek bar: MPRIS only reports position when asked.
  property real pos: 0
  property real len: 0
  function fmt(sec) {
    sec = Math.max(0, Math.floor(sec))
    var m = Math.floor(sec / 60), s = sec % 60
    return m + ":" + (s < 10 ? "0" : "") + s
  }
  function syncPosition() {
    if (!player) { pos = 0; len = 0; return }
    if (player.positionSupported) player.positionChanged()
    pos = player.position || 0
    len = player.length || 0
  }
  Timer {
    interval: 1000
    repeat: true
    running: root.expanded && root.hasMedia && (root.page === 0 || root.page === root.lyricsPage)
    triggeredOnStart: true
    onTriggered: root.syncPosition()
  }

  // ---- Lyrics: live, time-synced lyrics on the third card. Off unless
  //      "lyrics": true in this plugin's settings: each track is looked up on
  //      https://lrclib.net once while it plays, with track metadata from the
  //      player.
  readonly property bool lyricsEnabled: !!(settings && settings.lyrics === true)
  readonly property string lyricsUA: "OmaIsland/1.14.0 (+https://github.com/KushalMeghani1644/OmaIsland)"
  property var lyrics: null            // a Lyrics.build() shape for the current track
  property int lyricsSerial: 0
  readonly property int lyricsPage: 3
  readonly property int pageCount: lyricsEnabled ? 4 : 3
  readonly property bool hasSyncedLines: !!lyrics && lyrics.lines.length > 0
  readonly property bool hasPlainLines: !!lyrics && lyrics.plain !== ""
  readonly property int lyricIndex: hasSyncedLines ? Lyrics.activeLine(lyrics.lines, pos + 0.25) : -1
  onLyricsEnabledChanged: {
    if (page > pageCount - 1) page = 0
    if (lyricsEnabled) lyricsDebounce.restart()
  }
  function fetchLyrics() {
    if (!lyricsEnabled || !hasMedia || !player) return
    var title = Lyrics.cleanTitle(player.trackTitle || "")
    var artist = Lyrics.cleanArtist(player.trackArtist || "")
    if (title === "" || artist === "") { lyrics = Lyrics.build(null, trackKey); return }
    lyricsSerial++
    lyricsGetProc.mySerial = lyricsSerial
    lyricsGetProc.running = false
    lyricsGetProc.command = ["curl", "-fsS", "--max-time", "10", "-A", root.lyricsUA,
      "-H", "Accept: application/json",
      "https://lrclib.net/api/get?artist_name=" + encodeURIComponent(artist)
        + "&track_name=" + encodeURIComponent(title)
        + (player.trackAlbum ? "&album_name=" + encodeURIComponent(String(player.trackAlbum)) : "")
        + (player.length ? "&duration=" + Math.round(player.length) : "")]
    lyricsGetProc.running = true
  }
  Timer { id: lyricsDebounce; interval: 800; onTriggered: root.fetchLyrics() }
  function adoptLyrics(raw) {
    lyrics = Lyrics.build(Lyrics.isRecord(raw) ? raw : null, trackKey)
  }
  // An exact /get match is the best answer; anything else widens to /search,
  // where the closest candidate by artist and track length wins.
  function handleGetLyrics(text) {
    if (lyricsGetProc.mySerial !== lyricsSerial) return
    var rec = null
    try { rec = JSON.parse(text) } catch (e) { rec = null }
    if (Lyrics.isRecord(rec)) { adoptLyrics(rec); return }
    if (!hasMedia || !player) { lyrics = Lyrics.build(null, trackKey); return }
    var title = Lyrics.cleanTitle(player.trackTitle || "")
    var artist = Lyrics.cleanArtist(player.trackArtist || "")
    lyricsSerial++
    lyricsSearchProc.mySerial = lyricsSerial
    lyricsSearchProc.running = false
    lyricsSearchProc.command = ["curl", "-fsS", "--max-time", "10", "-A", root.lyricsUA,
      "-H", "Accept: application/json",
      "https://lrclib.net/api/search?artist_name=" + encodeURIComponent(artist)
        + "&track_name=" + encodeURIComponent(title)]
    lyricsSearchProc.running = true
  }
  function handleSearchLyrics(text) {
    if (lyricsSearchProc.mySerial !== lyricsSerial) return
    var list = null
    try { list = JSON.parse(text) } catch (e) { list = null }
    adoptLyrics(Array.isArray(list) ? Lyrics.pickCandidate(list,
      player ? player.trackArtist || "" : "", player ? player.trackTitle || "" : "",
      player ? player.length || 0 : 0) : null)
  }
  Process {
    id: lyricsGetProc
    property int mySerial: -1
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.handleGetLyrics(text) }
  }
  Process {
    id: lyricsSearchProc
    property int mySerial: -1
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.handleSearchLyrics(text) }
  }

  // ---- Takeover state. "" means idle; otherwise notif | volume | brightness |
  //      workspace | caps | charging | unplugged.
  property string takeover: ""
  property string tIcon: ""
  property string tAppName: ""
  property string tTitle: ""
  property string tBody: ""
  property var notificationActions: []
  property real tValue: 0
  property bool tHasAction: false
  property bool keepToast: false
  property bool hovered: false
  property bool peek: false
  // Held open from outside (the `expand` IPC used by scripts and screenshots).
  // It must not masquerade as a real hover, or the pill would never tuck again
  // once the caller walks away without asking it to fold.
  property bool forcedOpen: false
  property bool settingsMenuOpen: false
  property string settingsFocus: "battery"
  // A small action menu opened by right-clicking a Wi-Fi or Bluetooth row (or
  // its trailing dots). It lives inside the settings card, over the list.
  property bool settingsContextOpen: false
  property string settingsContextKind: ""
  property var settingsContextRow: null
  property real settingsContextX: 0
  property real settingsContextY: 0
  // A new secured Wi-Fi network needs a passphrase before it can be saved.
  // The prompt lives in the island instead of handing off to a bar panel that
  // may not be present, so adding a network always works.
  property bool wifiPromptOpen: false
  property string wifiPromptSsid: ""
  property string wifiPromptPassword: ""
  property string wifiPromptIdentity: ""
  property bool wifiPromptEnterprise: false
  property bool wifiPromptBusy: false
  property string wifiPromptError: ""
  property int page: 0               // hover card: 0 = now playing, 1 = controls, 2 = system, 3 = lyrics
  readonly property bool expanded: hovered || peek || forcedOpen || settingsMenuOpen || trayMenuOpen || wifiPromptOpen
  // Even a forgotten IPC expansion cannot pin the pill forever.
  Timer { id: forcedTimer; interval: 30000; onTriggered: root.forcedOpen = false }
  onForcedOpenChanged: if (forcedOpen) { forcedTimer.restart(); leaveTimer.stop() }

  function showTakeover(kind, icon, title, body, value, ms) {
    // Nothing takes the pill from under the cursor. A volume or brightness
    // change made on the card is already shown there, and morphing the card
    // into a capsule would drop the hover and tuck the pill a moment later.
    // finishNotification() leaves a toast to the shell while this holds.
    if (hovered || forcedOpen || settingsMenuOpen || trayMenuOpen) return
    takeover = kind; tIcon = icon; tTitle = title; tBody = body; tValue = value
    if (kind !== "notif") { tHasAction = false; keepToast = false }
    takeTimer.interval = ms
    takeTimer.restart()
  }
  function endTakeover() {
    takeover = ""
    takeTimer.stop()
    if (keepToast) { keepToast = false; toastKill.restart() }
  }
  Timer { id: takeTimer; onTriggered: root.endTakeover() }
  Timer { id: peekTimer; interval: 3000; onTriggered: root.peek = false }
  // A cursor that slips out of the hover zone gets a moment to come back
  // before the pill folds: drifting off an edge button should not tuck it.
  Timer {
    id: leaveTimer
    // A menu gets a slightly longer grace than the hover card, so a slip off
    // an edge row does not dismiss it mid-read. While the pointer stays on the
    // card the timer is stopped outright, so a menu never times out under you.
    interval: (root.settingsMenuOpen || root.trayMenuOpen) ? 700 : (root.expanded ? 500 : 250)
    onTriggered: {
      // A connect attempt already in flight finishes even if the pointer
      // wanders off; its exit handler folds the card if it is still outside.
      if (root.wifiPromptOpen && root.wifiPromptBusy) return
      root.hovered = false
      root.forcedOpen = false
      // Hovering away is the natural way out of a menu, just like the card.
      if (root.settingsMenuOpen) root.closeSettingsMenu()
      if (root.trayMenuOpen) root.closeTrayMenu()
    }
  }
  // Layer-shell hover can go stale: after a menu, a panel or a click the
  // compositor sometimes moves the pointer off the surface without sending a
  // leave, so the island stays expanded until the pointer is clicked away and
  // re-entered. While it is expanded, ask Hyprland where the pointer really is
  // and start the normal leave grace when it has left the hover zone.
  Process {
    id: cursorPosProc
    command: ["hyprctl", "-j", "cursorpos"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (!root.hovered) return
        var px = NaN, py = NaN
        try { var p = JSON.parse(text); px = Number(p.x); py = Number(p.y) } catch (e) { return }
        if (!isFinite(px) || !isFinite(py) || !win.screen || win.width <= 0) return
        // The layer surface is anchored top and horizontally centred; Qt does
        // not know the compositor's surface origin, so derive it from the
        // screen. Then compare against the same hover rectangle the mask uses.
        var originX = win.screen.x + (win.screen.width - win.width) / 2
        var originY = win.screen.y
        var inside = px >= originX + hitZone.x && px <= originX + hitZone.x + hitZone.width
          && py >= originY + hitZone.y && py <= originY + hitZone.y + hitZone.height
        if (inside) leaveTimer.stop()
        else if (!leaveTimer.running) leaveTimer.start()
      }
    }
  }
  Timer {
    id: cursorPosWatch
    interval: 300
    repeat: true
    running: root.hovered && root.autoHide
    onTriggered: if (!cursorPosProc.running) cursorPosProc.running = true
  }

  // Pop open for a moment when the track changes.
  property string lastTrack: ""
  readonly property string trackKey: hasMedia ? (player.trackTitle + "|" + player.trackArtist) : ""
  onTrackKeyChanged: {
    if (trackKey !== "" && trackKey !== lastTrack && playing) { peekPop(3000) }
    lastTrack = trackKey
    syncPosition()
    if (lyricsEnabled && trackKey !== "") { lyrics = null; lyricsDebounce.restart() }
  }

  // ---- Notifications: eavesdrop on the session bus. A notification with
  //      actions keeps the shell's toast alive until the card closes, since
  //      dismissing a toast also closes its actions.
  property int nStage: 0               // 0 idle, 1 reading strings, 2 awaiting actions, 3 reading actions
  property var nStrings: []
  property var nActions: []
  Process {
    id: dbusMon
    running: true
    command: ["dbus-monitor", "--session", "interface='org.freedesktop.Notifications',member='Notify'"]
    stdout: SplitParser {
      onRead: function(line) {
        if (line.indexOf("method call") === 0) {
          if (line.indexOf("member=Notify") !== -1) { root.nStage = 1; root.nStrings = []; root.nActions = [] }
          return
        }
        if (root.nStage === 0) return
        var t = line.trim()
        if (root.nStage === 2) { if (t === "array [") root.nStage = 3; return }
        if (root.nStage === 3 && t === "]") { root.nStage = 0; root.finishNotification(); return }
        var m = line.match(/^\s*string "(.*)"$/)
        if (!m) return
        if (root.nStage === 1) {
          root.nStrings.push(m[1].slice(0, 512))
          if (root.nStrings.length === 4) root.nStage = 2
        } else {
          if (root.nActions.length < 20) root.nActions.push(m[1].slice(0, 128))
        }
      }
    }
  }
  function finishNotification() {
    var s = nStrings
    if (s[0] === "omarchy-action" || (s[2] === "" && s[3] === "")) return
    // Silenced means silent: nothing on the island, and the toast stays suppressed.
    if (stDnd) return
    // While the pill is under the cursor its toast would be refused (see
    // showTakeover) and killing the shell's here would leave it unseen, so
    // the notification stays with the shell's own toast until the hover ends.
    if (hovered || forcedOpen || settingsMenuOpen || trayMenuOpen) return
    tAppName = BatteryModel.notificationText(s[0], 128)
    tIcon = BatteryModel.safeIconName(s[1])
    notificationActions = BatteryModel.notificationActions(nActions)
    var actionable = notificationActions.length > 0
    showTakeover("notif", "", BatteryModel.notificationText(s[2], 512),
      BatteryModel.notificationText(s[3], 1024), 0, actionable ? 8000 : 4500)
    tHasAction = actionable
    keepToast = actionable
    if (!actionable) toastKill.restart()
  }
  function dismissNotification() {
    keepToast = false
    endTakeover()
    Quickshell.execDetached(["omarchy-shell", "-q", "notifications", "dismissOne"])
  }
  function invokeNotification(actionIndex) {
    if (actionIndex > 0)
      Quickshell.execDetached(["omarchy-shell", "-q", "notifications", "invokeAction", String(actionIndex)])
    else
      Quickshell.execDetached(["omarchy-shell", "-q", "notifications", "invokeLast"])
    keepToast = false
    endTakeover()
  }
  function openNotificationActions() {
    keepToast = false
    endTakeover()
    Quickshell.execDetached(["omarchy-shell", "-q", "notifications", "keyboard"])
  }
  readonly property string notificationIconSource: {
    var icon = BatteryModel.safeIconName(tIcon)
    return icon ? Quickshell.iconPath(icon, true) : ""
  }

  // The island replaces the shell's own toast, so clear it as soon as it lands.
  // The notification stays in the shell's history.
  Process { id: killProc; command: ["omarchy-shell", "-q", "notifications", "dismissOne"] }
  Timer {
    id: toastKill
    interval: 60
    onTriggered: if (!killProc.running) killProc.running = true
  }

  // ---- Volume
  readonly property var sink: Pipewire.defaultAudioSink
  PwObjectTracker { objects: root.sink ? [root.sink] : [] }
  readonly property real vol: sink && sink.audio ? sink.audio.volume : -1
  readonly property bool muted: sink && sink.audio ? sink.audio.muted : false
  readonly property var source: Pipewire.defaultAudioSource
  PwObjectTracker { objects: root.source ? [root.source] : [] }
  readonly property real micVol: source && source.audio ? source.audio.volume : -1
  readonly property bool micMuted: source && source.audio ? source.audio.muted : false
  property bool volReady: false
  Timer { interval: 1500; running: true; onTriggered: root.volReady = true }
  onVolChanged: if (volReady && vol >= 0) showVolume()
  onMutedChanged: if (volReady) showVolume()
  function showVolume() {
    var v = muted ? 0 : vol
    showTakeover("volume", muted ? "󰝟" : (v < 0.34 ? "󰕿" : (v < 0.67 ? "󰖀" : "󰕾")),
      muted ? "Muted" : Math.round(v * 100) + "%", "", Math.min(1, v), 1400)
  }

  // ---- Brightness: discover the backlight device (intel_backlight,
  //      amdgpu_bl1, ...) rather than assuming one; the row hides when the
  //      machine has no backlight at all.
  property string backlightPath: ""
  property real brightMax: 1
  property real lastBright: -1
  property real brightVal: 0        // 0..1 as the hardware reports it
  Process {
    running: true
    command: ["sh", "-c", "ls -d /sys/class/backlight/* 2>/dev/null | head -1"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.backlightPath = text.trim() }
  }
  readonly property bool brightnessAvailable: backlightPath !== ""
  FileView {
    path: root.backlightPath === "" ? "" : root.backlightPath + "/max_brightness"
    onLoaded: {
      root.brightMax = Math.max(1, parseInt(text()))
      // The brightness read may have landed while max was still at its default.
      if (root.backlightPath !== "") brightFile.reload()
    }
  }
  FileView {
    id: brightFile
    path: root.backlightPath === "" ? "" : root.backlightPath + "/brightness"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      var b = parseInt(text())
      root.brightVal = Math.min(1, Math.max(0, b / root.brightMax))
      var first = root.lastBright < 0
      var changed = b !== root.lastBright
      root.lastBright = b
      if (first || !changed) return
      root.showTakeover("brightness", "󰃠", Math.round(root.brightVal * 100) + "%", "", root.brightVal, 1400)
    }
  }

  // ---- Workspace switch
  property string lastWs: ""
  readonly property string wsName: Hyprland.focusedWorkspace ? String(Hyprland.focusedWorkspace.name) : ""
  onWsNameChanged: {
    if (wsName === "") return
    if (lastWs !== "" && wsName !== lastWs) showTakeover("workspace", "󰍹", wsName, "", 0, 1000)
    lastWs = wsName
  }

  // ---- Caps lock: the keyboard LED is the source of truth.
  property string capsPath: ""
  property int capsState: -1
  Process {
    running: true
    command: ["sh", "-c", "ls -d /sys/class/leds/*capslock 2>/dev/null | head -1"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.capsPath = text.trim() }
  }
  // sysfs does not announce LED changes, so look every so often.
  Timer { interval: 350; repeat: true; running: root.capsPath !== ""; onTriggered: capsFile.reload() }
  FileView {
    id: capsFile
    path: root.capsPath !== "" ? root.capsPath + "/brightness" : ""
    onLoaded: {
      var v = parseInt(text()) > 0 ? 1 : 0
      var first = root.capsState < 0
      var changed = v !== root.capsState
      root.capsState = v
      if (first || !changed) return
      root.showTakeover("caps", "󰪛", v ? "Caps Lock On" : "Caps Lock Off", "", 0, 1200)
    }
  }

  // ---- Privacy: mic and camera in use.
  property bool micOn: false
  property bool camOn: false
  Process {
    id: privProc
    command: [Qt.resolvedUrl("priv.sh").toString().replace("file://", "")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        text.split("\n").forEach(function(l) {
          if (l.indexOf("mic=") === 0) root.micOn = l.slice(4) === "1"
          else if (l.indexOf("cam=") === 0) root.camOn = l.slice(4) === "1"
        })
      }
    }
  }
  Timer { interval: 2500; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!privProc.running) privProc.running = true }

  // ---- Status: the bar's indicators, world clocks and weather, folded into the pill.
  property bool stDnd: false
  property bool stNight: false
  property bool stAwake: false
  property bool stSudo: false
  property bool stRec: false
  property int stRem: 0
  property var clocks: []
  property string weather: ""
  // World clocks: set "clocks": [{ "label": "NYC", "tz": "America/New_York" }] in this plugin's settings.
  readonly property var clockZones: settings && Array.isArray(settings.clocks)
    ? settings.clocks.filter(function(c) { return c && typeof c.tz === "string" && /^[A-Za-z0-9_+\-\/]+$/.test(c.tz) }).slice(0, 3) : []
  readonly property var cityNames: clockZones.map(function(c) { return String(c.label || c.tz.split("/").pop()).slice(0, 5) })
  // Weather is off by default: "weather": true fetches the temperature from wttr.in every 30 minutes.
  readonly property bool weatherEnabled: !!(settings && settings.weather === true)

  readonly property var statusItems: [
    { kind: "dnd", label: "Silence notifications",   glyph: "󰂛", on: stDnd,  urgent: false },
    { kind: "night", label: "Night light", glyph: "󰔎", on: stNight, urgent: false },
    { kind: "awake", label: "Stay awake", glyph: "󰅶", on: stAwake, urgent: false },
    { kind: "sudo", label: "Passwordless sudo",  glyph: "󰟵", on: stSudo,  urgent: true },
    { kind: "rec", label: "Screen recording",   glyph: "󰻂", on: stRec,   urgent: true },
    { kind: "rem", label: "Reminders",   glyph: "󰢌", on: stRem > 0, urgent: false }
  ]
  // Mic and camera are read-only: they show while in use, like the iPhone's dots.
  readonly property var privacyItems: [
    { glyph: "󰍬", on: micOn, tint: orange },
    { glyph: "󰄀", on: camOn, tint: green }
  ]
  readonly property int activeCount: statusItems.filter(function(i) { return i.on }).length
    + privacyItems.filter(function(i) { return i.on }).length

  function pressStatus(kind) {
    if (kind === "dnd") { stDnd = !stDnd; Quickshell.execDetached(["omarchy", "toggle", "notification", "silencing"]) }
    else if (kind === "night") { stNight = !stNight; Quickshell.execDetached(["omarchy", "toggle", "nightlight"]) }
    else if (kind === "awake") { stAwake = !stAwake; Quickshell.execDetached(["omarchy", "toggle", "idle", "toggle"]) }
    else if (kind === "rem") Quickshell.execDetached(["omarchy-reminder", "-i"])
    else if (kind === "rec") {
      if (stRec) Quickshell.execDetached(["omarchy-capture-screenrecording", "--stop-recording"])
      else Quickshell.execDetached(["omarchy-menu", "toggle", "trigger.capture.screenrecord"])
    } else if (kind === "sudo") {
      if (stSudo) Quickshell.execDetached(["omarchy-sudo-passwordless", "--disable"])
      else Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", "omarchy-sudo-passwordless"])
      sudoRecheck.restart()
    }
    statusRecheck.restart()
  }
  Timer { id: statusRecheck; interval: 1500; onTriggered: root.refreshStatus() }

  Process {
    id: statusProc
    command: [Qt.resolvedUrl("status.sh").toString().replace("file://", "")].concat(root.clockZones.map(function(c) { return c.tz }))
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var tz = []
        text.split("\n").forEach(function(l) {
          if (l.indexOf("rec=") === 0) root.stRec = l.slice(4) === "1"
          else if (l.indexOf("rem=") === 0) root.stRem = parseInt(l.slice(4)) || 0
          else if (l.indexOf("tz=") === 0) tz.push(l.slice(3))
          else if (l.indexOf("dnd=") === 0) root.stDnd = l.slice(4) === "on"
          else if (l.indexOf("night=") === 0) root.stNight = l.slice(6) === "true"
          else if (l.indexOf("awake=") === 0) root.stAwake = l.slice(6) === "true"
        })
        root.clocks = tz
      }
    }
  }
  Process {
    id: sudoProc
    command: ["omarchy-sudo-passwordless", "--active"]
    onExited: function(code) { root.stSudo = code === 0 }
  }
  Process {
    id: weatherProc
    command: ["curl", "-fsS", "--max-time", "8", "https://wttr.in/?format=%t"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { var t = text.trim(); if (t.length > 0 && t.length < 24 && t.indexOf("<") < 0) root.weather = t }
    }
  }
  function refreshStatus() { if (!statusProc.running) statusProc.running = true }
  Timer { interval: 30000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshStatus() }
  Timer { interval: 1800000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (root.weatherEnabled && !weatherProc.running) weatherProc.running = true }
  Timer { id: sudoRecheck; interval: 4000; onTriggered: if (!sudoProc.running) sudoProc.running = true }
  Component.onCompleted: sudoProc.running = true
  // Quickshell fills the network list only while something asks for scans, so
  // the island runs the scanner while it is on screen, and keeps it running
  // for as long as the Wi-Fi menu is open even if the pointer wanders off.
  function syncWifiScanner() {
    if (wifiDevice) wifiDevice.scannerEnabled = hovered
      || (settingsMenuOpen && settingsFocus === "wifi")
  }
  onHoveredChanged: {
    if (hovered) { refreshStatus(); if (!sudoProc.running) sudoProc.running = true }
    else page = 0
    syncWifiScanner()
  }
  onSettingsFocusChanged: { closeSettingsContext(); syncWifiScanner() }

  // The passphrase goes in on stdin so it never shows up in the process list.
  Process {
    id: wifiConnectProc
    property string pendingPassword: ""
    property string errText: ""
    stdinEnabled: true
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: wifiConnectProc.errText = text
    }
    onStarted: {
      if (pendingPassword !== "") write(pendingPassword + "\n")
      pendingPassword = ""
    }
    onExited: function(code) {
      if (!root.wifiPromptBusy) return
      // The pointer may have left while the attempt was running; do not leave
      // the island pinned open once it is done.
      if (!root.hovered) {
        root.wifiPromptBusy = false
        root.closeSettingsMenu()
        return
      }
      if (code !== 0) {
        // nmcli's secret errors are noisy and mention internals ("passwd-file"),
        // so show one actionable line and keep the detail in the shell log.
        console.warn("island: wifi connect failed:", String(errText || "").trim())
        root.wifiConnectFailed()
        return
      }
      // A zero exit alone is not proof that the radio landed on this network;
      // confirm the active SSID before closing the form, so a connect that did
      // nothing cannot look like success.
      wifiVerifyProc.running = true
    }
  }
  // The helper's exit status is only the first half of the answer: read the
  // active connection back and compare it with the SSID that was requested.
  Process {
    id: wifiVerifyProc
    property bool handled: false
    command: ["omarchy-network-wifi", "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (wifiVerifyProc.handled) return
        wifiVerifyProc.handled = true
        var ok = false
        try { ok = String(JSON.parse(text).ssid || "") === root.wifiPromptSsid } catch (e) {}
        if (ok) root.wifiConnectSucceeded()
        else root.wifiConnectFailed()
      }
    }
    onExited: function(code) {
      if (handled || code === 0) return
      handled = true
      root.wifiConnectFailed()
    }
    onRunningChanged: if (running) handled = false
  }

  // ---- System glance: only sampled while the system card (page 2) is on screen.
  property var cpuHist: []
  property var netHist: []
  property real cpuNow: 0
  property int memNow: 0
  property real rxRate: 0
  property real txRate: 0
  property var lastCpu: null
  property var lastNet: null
  property double lastNetAt: 0
  readonly property int histLen: 24

  function pushHist(arr, v) {
    var next = arr.concat([v])
    return next.length > histLen ? next.slice(next.length - histLen) : next
  }
  function rate(bytes) {
    if (bytes >= 1048576) return (bytes / 1048576).toFixed(1) + " MB/s"
    if (bytes >= 1024) return Math.round(bytes / 1024) + " KB/s"
    return Math.round(bytes) + " B/s"
  }
  Process {
    id: sysProc
    command: [Qt.resolvedUrl("sys.sh").toString().replace("file://", "")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var now = Date.now()
        text.split("\n").forEach(function(l) {
          if (l.indexOf("cpu=") === 0) {
            var p = l.slice(4).split(" ").map(Number)
            if (root.lastCpu) {
              var dt = p[0] - root.lastCpu[0], di = p[1] - root.lastCpu[1]
              root.cpuNow = dt > 0 ? Math.max(0, Math.min(1, 1 - di / dt)) : 0
              root.cpuHist = root.pushHist(root.cpuHist, root.cpuNow)
            }
            root.lastCpu = p
          } else if (l.indexOf("mem=") === 0) {
            root.memNow = parseInt(l.slice(4)) || 0
          } else if (l.indexOf("net=") === 0) {
            var n = l.slice(4).split(" ").map(Number)
            if (root.lastNet && now > root.lastNetAt) {
              var secs = (now - root.lastNetAt) / 1000
              root.rxRate = Math.max(0, (n[0] - root.lastNet[0]) / secs)
              root.txRate = Math.max(0, (n[1] - root.lastNet[1]) / secs)
              root.netHist = root.pushHist(root.netHist, root.rxRate + root.txRate)
            }
            root.lastNet = n
            root.lastNetAt = now
          }
        })
      }
    }
  }
  Timer {
    interval: 1500
    repeat: true
    running: root.expanded && root.page === 2
    triggeredOnStart: true
    onTriggered: if (!sysProc.running) sysProc.running = true
  }

  // `omarchy-shell io.github.kushalmeghani1644.island <fn>`: drive and inspect the island from scripts.
  ShellIpc {
    target: "io.github.kushalmeghani1644.island"
    function press(kind: string): string { root.pressStatus(kind); return "ok" }
    function media(action: string): string {
      var p = root.player
      if (!p) return "none"
      if (action === "prev") p.previous(); else if (action === "next") p.next(); else p.togglePlaying()
      return "ok"
    }
    function expand(on: string): string { root.forcedOpen = on === "1"; return "ok" }
    function setOpacity(v: string): string { var f = parseFloat(v); if (isNaN(f)) return "invalid"; root.saveOpacity(Math.max(0.3, Math.min(1, f))); return "ok" }
    function setPage(n: string): string { root.page = Math.max(0, Math.min(root.pageCount - 1, parseInt(n) || 0)); return "ok" }
    // `menu battery|wifi|bluetooth` opens that hidden section (and toggles it
    // closed when it is already showing), for scripts and screenshots.
    function menu(section: string): string {
      var s = String(section || "")
      if (s !== "battery" && s !== "wifi" && s !== "bluetooth") return "invalid"
      root.toggleSettingsMenu(s)
      return root.settingsMenuOpen ? root.settingsFocus : "closed"
    }
    // `preview charging|unplugged` plays the power arrival without waiting for
    // a real plug, for scripts and screenshots.
    function preview(kind: string): string {
      var k = String(kind || "")
      if (k === "charging" || k === "plug") {
        root.playChargingArrival()
        return root.takeover === "charging" ? "ok" : "suppressed"
      }
      if (k === "unplugged" || k === "battery") {
        root.chargeFill = root.batteryFraction
        root.showTakeover("unplugged", "", strings.t("battery.onBattery"), "", root.batteryFraction, 2400)
        return root.takeover === "unplugged" ? "ok" : "suppressed"
      }
      return "invalid"
    }
    function scroll(dir: string): string { root.scrollVolume(dir === "up" ? 1 : -1); return "ok" }
    // `tray open <id>` opens that app's own menu inside the island, for scripts
    // and screenshots. The id is the StatusNotifierItem Id (e.g. TelegramDesktop).
    function tray(action: string, id: string): string {
      if (String(action) !== "open") return "invalid"
      var items = root.trayItems
      for (var i = 0; i < items.length; i++) {
        if (String(items[i].id || "") === String(id || "")) {
          root.openTrayMenu(items[i])
          return root.trayMenuOpen ? "open" : "closed"
        }
      }
      return "not-found"
    }
    // `context wifi <ssid>` / `context bluetooth <address>` opens the row's
    // action menu, for scripts and screenshots (the pointer path is the same).
    function context(kind: string, key: string): string {
      if (kind !== "wifi" && kind !== "bluetooth") return "invalid"
      var rows = kind === "wifi" ? root.wifiNetworkRows : root.bluetoothRows
      for (var i = 0; i < rows.length; i++) {
        var row = rows[i]
        var id = kind === "wifi" ? row.ssid : row.address
        if (String(id) === String(key || "")) {
          root.openSettingsContext(kind, row, 18, 54 + 16 + 2 + i * 27)
          return root.settingsContextOpen ? "open" : "closed"
        }
      }
      return "not-found"
    }
    // `prompt <ssid>` opens the passphrase prompt for a Wi-Fi network, for
    // scripts and screenshots (the row click path is the same).
    function prompt(ssid: string): string {
      var rows = root.wifiNetworkRows
      for (var i = 0; i < rows.length; i++) {
        if (String(rows[i].ssid) === String(ssid || "")) {
          root.openWifiPrompt(rows[i])
          return root.wifiPromptOpen ? "open" : "closed"
        }
      }
      return "not-found"
    }
    // `panel wifi` (or the raw widget id, omarchy.network) opens that bar panel.
    function panel(name: string): string {
      var map = { wifi: "omarchy.network", network: "omarchy.network", bluetooth: "omarchy.bluetooth",
        volume: "omarchy.audio", audio: "omarchy.audio", ai: "omarchy.agents", agents: "omarchy.agents",
        power: "omarchy.power", display: "omarchy.monitor", monitor: "omarchy.monitor" }
      var target = map[String(name || "").toLowerCase()] || String(name || "")
      root.openPanel(target)
      return "ok"
    }
    function state(): string {
      return JSON.stringify({ dnd: root.stDnd, night: root.stNight, awake: root.stAwake, sudo: root.stSudo,
        rec: root.stRec, rem: root.stRem, media: root.hasMedia, playing: root.playing, weather: root.weather,
        mic: root.micOn, cam: root.camOn, caps: root.capsState, page: root.page, pos: root.pos, len: root.len,
        cpu: root.cpuNow, mem: root.memNow, rx: root.rxRate, tx: root.txRate, hasAction: root.tHasAction,
        tip: root.tipText, tipPending: root.tipPending, tipCx: root.tipCx, clocks: root.clocks, takeover: root.takeover, expanded: root.expanded, w: root.targetW, h: root.targetH,
        lyrics: root.lyricsEnabled, lyricIdx: root.lyricIndex, lyricLines: root.hasSyncedLines ? root.lyrics.lines.length : 0,
        pillW: Math.round(pill.width), pillY: Math.round(pill.y),
        wifi: root.wifiLabel, bt: root.btLabel, bright: Math.round(Math.max(0, root.brightVal) * 100), tucked: root.tucked, home: root.desktopEmpty, peek: root.peek,
        panel: root.panelOpen, hovered: root.hovered, forced: root.forcedOpen,
        settingsMenu: root.settingsMenuOpen, settingsFocus: root.settingsFocus,
        settingsContext: root.settingsContextOpen, settingsKind: root.settingsContextKind,
        wifiPrompt: root.wifiPromptOpen, wifiPromptSsid: root.wifiPromptSsid,
        wifiPromptBusy: root.wifiPromptBusy, wifiPromptError: root.wifiPromptError,
        trayMenu: root.trayMenuOpen, trayTitle: root.trayMenuTitle, trayDepth: root.trayMenuDepth,
        tray: root.trayItems.map(function(t) { return String(t.id || "") }),
        zone: [Math.round(hitZone.x), Math.round(hitZone.y), Math.round(hitZone.width), Math.round(hitZone.height)],
        pillH: Math.round(pill.height),
        controls: root.panelControls.map(function(c) { return c.id }) })
    }
  }

  function scrollVolume(dir) {
    Quickshell.execDetached(["wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", "2%" + (dir > 0 ? "+" : "-")])
  }
  function toggleMute() {
    if (sink && sink.audio) sink.audio.muted = !sink.audio.muted
    else Quickshell.execDetached(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
  }
  function toggleMicMute() {
    if (source && source.audio) source.audio.muted = !source.audio.muted
    else Quickshell.execDetached(["wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle"])
  }
  function volGlyph() {
    var v = muted ? 0 : vol
    return muted || vol < 0 ? "󰝟" : (v < 0.34 ? "󰕿" : (v < 0.67 ? "󰖀" : "󰕾"))
  }
  function launch(cmd) {
    hovered = false
    // Wait for the card to fold away so it is not in the screenshot.
    Quickshell.execDetached(["sh", "-c", "sleep 0.4; exec \"$@\"", "sh"].concat(cmd))
  }

  // ---- Panel controls: chevrons that open the bar's own panels (Wi-Fi,
  //      Bluetooth, volume, AI usage, power, display) so the top bar does not
  //      have to be touched at all. A chevron is offered only when its widget
  //      is actually on the bar: the panel opens from that widget's slot, so
  //      summoning a panel whose widget is not placed finds nothing.
  property var barWidgetIds: ({})
  // A clone keeps the trailing name: kushal.network for omarchy.network.
  function sameWidget(left, right) {
    if (left === right) return true
    var short = String(right).split(".").pop()
    return left.indexOf("." + short) === left.length - short.length - 1
  }
  function hasBarEntry(id) {
    for (var key in barWidgetIds)
      if (sameWidget(key, id)) return true
    return false
  }
  readonly property var panelCatalog: [
    { id: "omarchy.network", glyph: "󰤨", label: "Wi-Fi" },
    { id: "omarchy.bluetooth", glyph: "󰂯", label: "Bluetooth" },
    { id: "omarchy.audio", glyph: "󰕾", label: "Volume" },
    { id: "omarchy.agents", glyph: "󱚣", label: "AI usage" },
    { id: "omarchy.power", glyph: "󰁹", label: "Power" },
    { id: "omarchy.monitor", glyph: "󰃠", label: "Display" }
  ]
  readonly property var panelControls: panelCatalog.filter(function(c) { return hasBarEntry(c.id) })
  // The controls card has native rows for the first four; the rest stay chips.
  readonly property var footerPanels: panelCatalog.filter(function(c) {
    return c.id !== "omarchy.network" && c.id !== "omarchy.bluetooth"
      && c.id !== "omarchy.audio" && c.id !== "omarchy.monitor" && hasBarEntry(c.id)
  })
  // The card folds once the summoned panel reports open, with a short fuse
  // in case it never does: between the summons and the panel opening neither
  // the hover nor the panel holds the pill, and folding in that beat would
  // let the pill start tucking and bounce back when the hold arrives.
  Timer { id: panelFold; interval: 600; onTriggered: root.hovered = false }
  onPanelOpenChanged: if (panelOpen && panelFold.running) { panelFold.stop(); hovered = false }
  function openPanel(id) {
    // The stock panel only exists while its widget is placed on the bar. If it
    // is not, summoning it does nothing and the fold below would just tuck the
    // island for no reason.
    if (!hasBarEntry(id)) return
    panelFold.restart()
    // The shell summons the widget's panel over IPC; it answers "unknown"
    // into its own log when the widget is gone, so a stale chip is harmless.
    Quickshell.execDetached(["omarchy-shell", "shell", "summon", id])
  }
  function toggleSettingsMenu(section) {
    if (section !== "battery" && section !== "wifi" && section !== "bluetooth") return
    if (trayMenuOpen) closeTrayMenu()
    if (settingsMenuOpen && settingsFocus === section) {
      settingsMenuOpen = false
      settingsContextOpen = false
      if (wifiPromptOpen) closeWifiPrompt()
      return
    }
    settingsFocus = section
    settingsContextOpen = false
    settingsMenuOpen = true
    endTakeover()
    peek = false
    peekTimer.stop()
    // A pending hover-leave timer must not fold a menu that was just opened
    // from the keyboard.
    leaveTimer.stop()
  }
  function closeSettingsMenu() {
    settingsMenuOpen = false
    settingsContextOpen = false
    if (wifiPromptOpen) closeWifiPrompt()
  }
  // ---- New secured network: ask for the passphrase inside the island.
  function openWifiPrompt(row) {
    if (!row || row.ssid === "") return
    if (!settingsMenuOpen || settingsFocus !== "wifi") {
      settingsFocus = "wifi"
      settingsMenuOpen = true
    }
    closeSettingsContext()
    wifiPromptSsid = String(row.ssid)
    wifiPromptPassword = ""
    wifiPromptIdentity = ""
    wifiPromptEnterprise = !!row.enterprise
    wifiPromptError = ""
    wifiPromptBusy = false
    wifiPromptOpen = true
    leaveTimer.stop()
    Qt.callLater(function() {
      if (wifiPromptEnterprise && wifiIdentityInput) wifiIdentityInput.forceActiveFocus()
      else if (wifiPasswordInput) wifiPasswordInput.forceActiveFocus()
    })
  }
  function closeWifiPrompt() {
    if (!wifiPromptOpen && !wifiConnectProc.running) return
    wifiPromptOpen = false
    wifiPromptPassword = ""
    wifiPromptIdentity = ""
    wifiPromptError = ""
    wifiPromptBusy = false
    // Cancel in-flight work and ignore any callback it already queued.
    wifiVerifyProc.handled = true
    if (wifiVerifyProc.running) wifiVerifyProc.running = false
    if (wifiConnectProc.running) wifiConnectProc.running = false
    Qt.callLater(function() {
      if (root.settingsMenuOpen && keyCatcher) keyCatcher.forceActiveFocus()
    })
  }
  function wifiConnectSucceeded() {
    if (!wifiPromptOpen) return
    wifiPromptBusy = false
    wifiPromptOpen = false
    wifiPromptPassword = ""
    wifiPromptIdentity = ""
    wifiPromptError = ""
    // Keep the Wi-Fi menu open: the new network rises to the top.
    menuTick++
    Qt.callLater(function() {
      if (settingsMenuOpen && keyCatcher) keyCatcher.forceActiveFocus()
    })
  }
  function wifiConnectFailed() {
    if (!wifiPromptOpen) return
    wifiPromptBusy = false
    wifiPromptError = strings.t("wifi.connectFailed")
    Qt.callLater(function() { if (wifiPasswordInput) wifiPasswordInput.forceActiveFocus() })
  }
  function submitWifiPrompt() {
    if (wifiPromptBusy || wifiPromptSsid === "") return
    if (wifiPromptEnterprise && wifiPromptIdentity.trim() === "") {
      wifiPromptError = strings.t("wifi.identityRequired")
      if (wifiIdentityInput) wifiIdentityInput.forceActiveFocus()
      return
    }
    if (wifiPromptPassword === "") {
      wifiPromptError = strings.t("wifi.passwordRequired")
      if (wifiPasswordInput) wifiPasswordInput.forceActiveFocus()
      return
    }
    wifiPromptError = ""
    wifiPromptBusy = true
    var cmd = ["omarchy-network-wifi", "connect"]
    if (root.wifiDevice && root.wifiDevice.name) cmd = cmd.concat(["--interface", root.wifiDevice.name])
    if (wifiPromptEnterprise) cmd = cmd.concat(["--identity", wifiPromptIdentity.trim()])
    cmd = cmd.concat(["--password-stdin", "--", wifiPromptSsid])
    wifiConnectProc.pendingPassword = wifiPromptPassword
    wifiConnectProc.command = cmd
    wifiConnectProc.running = true
  }
  function openSettingsContext(kind, row, x, y) {
    if (!row) return
    // The row path always has its section open; the IPC path may be called
    // from a tucked pill, so open the section too.
    if (!settingsMenuOpen || settingsFocus !== kind) {
      settingsFocus = kind
      settingsMenuOpen = true
    }
    settingsContextKind = kind
    settingsContextRow = row
    settingsContextX = x
    settingsContextY = y
    settingsContextOpen = true
    // Keep the card open while the action menu is on screen, even if the
    // pointer grazes the edge on its way to it.
    leaveTimer.stop()
  }
  function closeSettingsContext() {
    settingsContextOpen = false
    settingsContextRow = null
  }
  function settingsContextAction(action) {
    var row = settingsContextRow
    var kind = settingsContextKind
    if (!row) return
    closeSettingsContext()
    if (action === "panel") {
      var panelId = kind === "wifi" ? "omarchy.network" : "omarchy.bluetooth"
      if (!hasBarEntry(panelId)) return
      closeSettingsMenu()
      openPanel(panelId)
      return
    }
    if (kind === "wifi") {
      if (action === "forget") forgetWifiNetwork(row)
      else pressWifiRow(row)
      return
    }
    if (action === "forget") forgetBluetoothDevice(row)
    else if (action === "trust") toggleBluetoothTrust(row)
    else pressBluetoothRow(row)
  }
  readonly property var settingsContextActions: {
    var row = settingsContextRow
    if (!row) return []
    var out = []
    if (settingsContextKind === "wifi") {
      out.push({ id: "toggle", label: row.connected ? strings.t("wifi.disconnect") : strings.t("wifi.connect") })
      if (row.known) out.push({ id: "forget", label: strings.t("wifi.forget"), danger: true })
      // Only offer the stock panel when its widget is actually on the bar;
      // otherwise the action has nothing to open.
      if (hasBarEntry("omarchy.network")) out.push({ id: "panel", label: strings.t("wifi.settings") })
    } else {
      out.push({ id: "toggle", label: row.connected ? strings.t("bluetooth.disconnect")
        : (row.known ? strings.t("bluetooth.connect") : strings.t("bluetooth.pair")) })
      if (row.known) out.push({ id: "forget", label: strings.t("bluetooth.forget"), danger: true })
      if (row.known) out.push({ id: "trust", label: row.trusted ? strings.t("bluetooth.untrust") : strings.t("bluetooth.trust") })
      if (hasBarEntry("omarchy.bluetooth")) out.push({ id: "panel", label: strings.t("bluetooth.settings") })
    }
    return out
  }
  // The surface only takes keyboard focus while a menu is open; give the key
  // catcher active focus then so Escape can close it.
  onSettingsMenuOpenChanged: {
    syncWifiScanner()
    if (!settingsMenuOpen) {
      closeSettingsContext()
      if (wifiPromptOpen) closeWifiPrompt()
    }
    if (settingsMenuOpen) Qt.callLater(function() {
      if (keyCatcher) keyCatcher.forceActiveFocus()
    })
  }

  // ---- System tray: the same StatusNotifierItems the bar's tray reads. The
  //      icons live on the controls card, and each app's own D-Bus menu opens
  //      inside the island (Quickshell cannot show platform menus outside
  //      QApplication mode, so the island renders the entries itself).
  readonly property var trayItems: {
    var values = SystemTray.items ? SystemTray.items.values : []
    var out = []
    for (var i = 0; i < values.length; i++) {
      var item = values[i]
      if (!item || item.status === Status.Passive) continue
      out.push(item)
    }
    return out
  }
  readonly property bool trayRowVisible: trayItems.length > 0
  // A dozen chips fit across the card; beyond that the bar's own tray widget
  // is the place to manage the long tail.
  readonly property var trayVisibleItems: trayItems.length > 12 ? trayItems.slice(0, 11) : trayItems
  readonly property int trayOverflow: Math.max(0, trayItems.length - trayVisibleItems.length)
  function trayLabel(item) {
    if (!item) return ""
    var tip = String(item.tooltipTitle || "").trim()
    if (tip !== "") return tip
    var title = String(item.title || "").trim()
    if (title !== "") return title
    var id = String(item.id || "")
    var slash = id.lastIndexOf("/")
    return slash !== -1 ? id.substring(slash + 1) : id
  }
  property var trayMenuOwner: null
  property var trayMenuStack: []
  readonly property bool trayMenuOpen: trayMenuOwner !== null
  readonly property int trayMenuDepth: trayMenuStack.length
  readonly property var trayMenuEntries: {
    var model = trayMenuDepth > 0 ? trayMenuStack[trayMenuDepth - 1].opener.children
      : trayMenuOpener.children
    return model && model.values ? model.values : []
  }
  readonly property string trayMenuTitle: {
    if (trayMenuDepth > 0) return String(trayMenuStack[trayMenuDepth - 1].title || "")
    if (!trayMenuOwner) return ""
    var title = String(trayMenuOwner.title || "").trim()
    return title !== "" ? title : trayLabel(trayMenuOwner)
  }
  // Most SNI apps repeat their own name as the first, submenu-bearing row and
  // pad the top with a separator. Those describe the app, not an action, so
  // the island's header already carries them.
  function trayMenuRows() {
    var entries = trayMenuEntries
    var out = []
    var ownerTitle = String(trayMenuOwner ? (trayMenuOwner.title || "") : "").toLowerCase()
    for (var i = 0; i < entries.length; i++) {
      var entry = entries[i]
      if (!entry) continue
      if (trayMenuDepth === 0 && i === 0 && entry.hasChildren
          && String(entry.text || "").toLowerCase() === ownerTitle) continue
      if (trayMenuDepth === 0 && i <= 1 && entry.isSeparator) continue
      out.push(entry)
    }
    return out
  }
  Component { id: trayOpenerComponent; QsMenuOpener {} }

  function resetTrayMenu() {
    // Clear the reactive stack before tearing anything down, then destroy
    // deepest first: an inner opener's entry belongs to its parent's model.
    var openers = trayMenuStack
    trayMenuStack = []
    for (var i = openers.length - 1; i >= 0; i--) openers[i].opener.destroy()
  }
  function openTrayMenu(item) {
    if (!item) return
    // Apps that publish no D-Bus menu (Wine) draw their own at the pointer.
    if (!item.hasMenu) {
      Quickshell.execDetached(["omarchy-tray-context-menu", String(item.id || "")])
      return
    }
    if (!item.menu) return
    if (settingsMenuOpen) closeSettingsMenu()
    resetTrayMenu()
    trayMenuOwner = item
    leaveTimer.stop()
    endTakeover()
    peek = false
    peekTimer.stop()
    Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
  }
  function closeTrayMenu() {
    resetTrayMenu()
    trayMenuOwner = null
  }
  function enterTraySubmenu(entry, title) {
    if (!entry) return
    var opener = trayOpenerComponent.createObject(root, { menu: entry })
    if (!opener) return
    var stack = trayMenuStack.slice()
    stack.push({ opener: opener, title: String(title || "") })
    trayMenuStack = stack
    if (trayMenuList) trayMenuList.contentY = 0
  }
  function leaveTraySubmenu() {
    if (trayMenuStack.length === 0) return
    var stack = trayMenuStack.slice()
    var top = stack.pop()
    trayMenuStack = stack
    top.opener.destroy()
    if (trayMenuList) trayMenuList.contentY = 0
  }
  function pressTrayItem(item, button) {
    if (!item) return
    if (button === Qt.RightButton) openTrayMenu(item)
    else if (button === Qt.MiddleButton) item.secondaryActivate()
    else if (item.onlyMenu) openTrayMenu(item)
    else item.activate()
  }
  function triggerTrayEntry(entry) {
    if (!entry || entry.isSeparator || !entry.enabled) return
    if (entry.hasChildren) { enterTraySubmenu(entry, entry.text); return }
    entry.triggered()
    closeTrayMenu()
  }
  function trayIconSymbolic(icon) {
    var name = String(icon || "").split("?")[0]
    return name.slice(-9) === "-symbolic"
  }
  onTrayMenuOpenChanged: if (trayMenuOpen) Qt.callLater(function() {
    if (keyCatcher) keyCatcher.forceActiveFocus()
  })
  // If the app behind an open menu exits, do not leave its menu on screen.
  onTrayItemsChanged: if (trayMenuOwner && trayItems.indexOf(trayMenuOwner) === -1) closeTrayMenu()

  // ---- Native controls: the same services the bar's own panels use, wired
  //      into rows on the controls card. Toggles and sliders act right on the
  //      service objects; the chevron on each row opens the full panel for the
  //      deeper flows (network lists, pairing, the per-app mixer).
  readonly property var netDevices: Networking.devices ? Networking.devices.values : []
  function findNetDevice(type) {
    var fallback = null
    for (var i = 0; i < netDevices.length; i++) {
      var d = netDevices[i]
      if (!d || d.type !== type) continue
      if (d.connected) return d
      if (!fallback) fallback = d
    }
    return fallback
  }
  readonly property var wifiDevice: findNetDevice(DeviceType.Wifi)
  readonly property var connectedWifi: {
    var nets = wifiDevice && wifiDevice.networks ? wifiDevice.networks.values : []
    for (var i = 0; i < nets.length; i++)
      if (nets[i] && nets[i].connected) return nets[i]
    return null
  }
  readonly property bool wifiTogglable: Networking.backend === NetworkBackendType.NetworkManager
  readonly property string wifiLabel: !wifiTogglable ? "Network unavailable"
    : !Networking.wifiEnabled ? "Wi-Fi off"
    : (connectedWifi && connectedWifi.name) ? String(connectedWifi.name)
    : (wifiDevice && wifiDevice.connected) ? "Connected"
    : "Not connected"

  readonly property var btAdapter: Bluetooth.defaultAdapter
  readonly property var btDevices: Bluetooth.devices ? Bluetooth.devices.values : []
  readonly property string btConnectedName: {
    for (var i = 0; i < btDevices.length; i++)
      if (btDevices[i] && btDevices[i].connected) return String(btDevices[i].name || "Connected")
    return ""
  }
  readonly property string btLabel: !btAdapter ? "No adapter"
    : !btAdapter.enabled ? "Bluetooth off"
    : btConnectedName !== "" ? btConnectedName
    : "Not connected"

  // ---- Hidden menus: the same NetworkManager and BlueZ objects Omarchy's own
  //      panels read, projected into compact clickable rows. Rows carry plain
  //      values rather than live service objects, so a scan that removes a
  //      network or device cannot leave a delegate holding a dangling wrapper.
  property int menuTick: 0
  Timer {
    interval: 2000
    repeat: true
    running: root.settingsMenuOpen
    triggeredOnStart: true
    onTriggered: root.menuTick++
  }

  function wifiSignalGlyph(strength) {
    var s = Number(strength) || 0
    return s >= 0.6 ? "󰤨" : s >= 0.5 ? "󰤥" : s >= 0.4 ? "󰤢" : s >= 0.15 ? "󰤟" : "󰤯"
  }
  function wifiIsSecured(security) {
    return security !== WifiSecurityType.Open && security !== WifiSecurityType.Owe
  }
  readonly property var wifiNetworkRows: {
    var tick = root.menuTick
    if (tick < 0) return []
    var nets = root.wifiDevice && root.wifiDevice.networks ? root.wifiDevice.networks.values : []
    var rows = []
    for (var i = 0; i < nets.length; i++) {
      var n = nets[i]
      if (!n || !n.name || String(n.name) === "") continue
      if (!n.connected && !n.known && !(Number(n.signalStrength) > 0.05)) continue
      rows.push({
        ssid: String(n.name),
        connected: !!n.connected,
        known: !!n.known,
        signal: Number(n.signalStrength) || 0,
        secured: root.wifiIsSecured(n.security),
        enterprise: n.security === WifiSecurityType.WpaEap || n.security === WifiSecurityType.Wpa2Eap
      })
    }
    rows.sort(function(a, b) {
      if (a.connected !== b.connected) return a.connected ? -1 : 1
      if (a.known !== b.known) return a.known ? -1 : 1
      return b.signal - a.signal
    })
    return rows
  }
  function wifiNetworkFor(ssid) {
    var nets = root.wifiDevice && root.wifiDevice.networks ? root.wifiDevice.networks.values : []
    for (var i = 0; i < nets.length; i++)
      if (nets[i] && String(nets[i].name || "") === ssid) return nets[i]
    return null
  }
  function pressWifiRow(row) {
    if (!row) return
    var net = root.wifiNetworkFor(row.ssid)
    if (!net) return
    if (net.connected) {
      var off = ["omarchy-network-wifi", "disconnect"]
      if (root.wifiDevice && root.wifiDevice.name) off = off.concat(["--", root.wifiDevice.name])
      Quickshell.execDetached(off)
      return
    }
    // Saved profiles and open networks connect straight from here. A new
    // secured network needs a passphrase; ask for it in the island so adding a
    // network does not depend on a bar panel being present.
    if (!row.known && row.secured) {
      root.openWifiPrompt(row)
      return
    }
    var on = ["omarchy-network-wifi", "connect"]
    if (root.wifiDevice && root.wifiDevice.name) on = on.concat(["--interface", root.wifiDevice.name])
    on = on.concat(["--", row.ssid])
    Quickshell.execDetached(on)
  }
  function forgetWifiNetwork(row) {
    if (!row || row.ssid === "") return
    Quickshell.execDetached(["omarchy-network-wifi", "forget", "--ssid", String(row.ssid)])
  }
  function toggleWifiRadio() {
    Quickshell.execDetached(["omarchy-network-wifi", Networking.wifiEnabled ? "off" : "on"])
  }

  function bluetoothLabel(dev) {
    if (!dev) return ""
    var name = String(dev.name || dev.deviceName || "")
    return name !== "" ? name : String(dev.address || "")
  }
  function bluetoothKnown(dev) {
    return !!(dev && (dev.paired || dev.bonded || dev.trusted))
  }
  readonly property var bluetoothRows: {
    var tick = root.menuTick
    if (tick < 0) return []
    var list = Bluetooth.devices ? Bluetooth.devices.values : []
    var rows = []
    for (var i = 0; i < list.length; i++) {
      var d = list[i]
      if (!d) continue
      var known = root.bluetoothKnown(d)
      if (!d.connected && !known && !(root.btAdapter && root.btAdapter.discovering)) continue
      var label = root.bluetoothLabel(d)
      if (label === "") continue
      rows.push({
        address: String(d.address || ""),
        name: label,
        connected: !!d.connected,
        known: known,
        trusted: !!(d.trusted || d.bonded),
        battery: d.batteryAvailable ? Number(d.battery) : -1
      })
    }
    rows.sort(function(a, b) {
      if (a.connected !== b.connected) return a.connected ? -1 : 1
      if (a.known !== b.known) return a.known ? -1 : 1
      return a.name.localeCompare(b.name)
    })
    return rows
  }
  function bluetoothDeviceFor(address) {
    var list = Bluetooth.devices ? Bluetooth.devices.values : []
    for (var i = 0; i < list.length; i++)
      if (list[i] && String(list[i].address || "") === address) return list[i]
    return null
  }
  function pressBluetoothRow(row) {
    if (!row || row.address === "") return
    var action = row.connected ? "disconnect" : (row.known ? "connect" : "pair")
    Quickshell.execDetached(["omarchy-bluetooth", action, "--", row.address])
  }
  function forgetBluetoothDevice(row) {
    if (!row || row.address === "") return
    Quickshell.execDetached(["omarchy-bluetooth", "forget", "--", String(row.address)])
  }
  function toggleBluetoothTrust(row) {
    if (!row || row.address === "") return
    Quickshell.execDetached(["omarchy-bluetooth", row.trusted ? "untrust" : "trust", "--", String(row.address)])
  }
  function toggleBluetoothRadio() {
    if (root.btAdapter) Quickshell.execDetached(["omarchy-bluetooth", root.btAdapter.enabled ? "off" : "on"])
  }

  // Discovery runs only while the Bluetooth section is on screen. BlueZ
  // rejects a start while the adapter is powering up and a scan can also time
  // out on its own, so keep nudging it back on. The debt flag lets the stop
  // below survive a write that BlueZ had not confirmed yet, the same guard
  // Omarchy's own Bluetooth panel uses to avoid leaking an inquiry session.
  readonly property bool btScanning: settingsMenuOpen && settingsFocus === "bluetooth"
    && btAdapter !== null && btAdapter.enabled
  property bool btOwesStop: false
  Timer {
    interval: 1000
    repeat: true
    triggeredOnStart: true
    running: root.btScanning && !root.btAdapter.discovering
    onTriggered: {
      root.btOwesStop = true
      root.btAdapter.discovering = true
    }
  }
  Timer {
    interval: 1000
    repeat: true
    running: !root.btScanning && root.btOwesStop
      && root.btAdapter !== null && root.btAdapter.discovering
    onTriggered: root.btAdapter.discovering = false
  }
  Connections {
    target: root.btAdapter
    function onDiscoveringChanged() {
      if (root.btAdapter && !root.btAdapter.discovering) root.btOwesStop = false
    }
  }

  readonly property string settingsTitle: settingsFocus === "wifi" ? strings.t("wifi.title")
    : settingsFocus === "bluetooth" ? strings.t("bluetooth.title") : strings.t("battery.title")
  readonly property string settingsGlyph: settingsFocus === "wifi"
      ? (root.connectedWifi ? "󰤨" : (Networking.wifiEnabled ? "󰤭" : "󰤮"))
    : settingsFocus === "bluetooth"
      ? (root.btAdapter && root.btAdapter.enabled ? (root.btConnectedName !== "" ? "󰂱" : "󰂯") : "󰂲")
    : root.batteryGlyph
  readonly property string settingsStatus: settingsFocus === "wifi" ? root.wifiLabel
    : settingsFocus === "bluetooth" ? root.btLabel
    : root.batteryStateLabel + (root.batteryInfo.rate ? " · " + root.batteryReading("rate") : "")

  // ---- Battery: live UPower state, the same readings as the Omarchy power
  //      panel, and the battery service's persisted 24-hour usage tally.
  readonly property var batteryDevice: UPower.displayDevice
  readonly property bool batteryPresent: !!(batteryDevice && batteryDevice.isPresent)
  readonly property real batteryFraction: batteryPresent
    ? Math.max(0, Math.min(1, Number(batteryDevice.percentage) || 0)) : 0
  readonly property string batteryGlyph: {
    if (!batteryPresent) return "󰂑"
    if (!UPower.onBattery && batteryDevice.state !== UPowerDeviceState.FullyCharged) {
      var chargingIcons = ["󰢜", "󰂆", "󰂇", "󰂈", "󰢝", "󰂉", "󰢞", "󰂊", "󰂋", "󰂅"]
      return chargingIcons[Math.max(0, Math.min(9, Math.floor(batteryFraction * 10)))]
    }
    var icons = ["󰁺", "󰁻", "󰁼", "󰁽", "󰁾", "󰁿", "󰂀", "󰂁", "󰂂", "󰁹"]
    return icons[Math.max(0, Math.min(9, Math.floor(batteryFraction * 10)))]
  }
  readonly property bool batteryPageActive: settingsMenuOpen && settingsFocus === "battery"
  readonly property string batteryStateLabel: {
    if (!batteryPresent) return strings.t("battery.notDetected")
    if (batteryDevice.state === UPowerDeviceState.FullyCharged) return strings.t("battery.fullyCharged")
    return UPower.onBattery ? strings.t("battery.discharging") : strings.t("battery.charging")
  }

  // ---- Charger arrival. UPower flips `onBattery` the moment the barrel/USB-C
  //      plug seats, which is the event the bar's own power widget does not
  //      announce. Give it a small green arrival animation instead.
  readonly property bool acOnline: !UPower.onBattery
  property bool powerReady: false
  property bool lastAcOnline: false
  property real chargeFill: 0
  property real chargePop: 1
  property real chargeSheen: 0
  // Let UPower settle after login before treating a change as a real plug
  // event; otherwise a machine that boots on AC would announce itself.
  Timer {
    interval: 2000; running: true
    onTriggered: { root.lastAcOnline = root.acOnline; root.powerReady = true }
  }
  NumberAnimation {
    id: chargeFillAnim
    target: root; property: "chargeFill"
    from: 0; to: root.batteryFraction
    duration: 1000; easing.type: Easing.OutCubic
  }
  NumberAnimation {
    id: chargePopAnim
    target: root; property: "chargePop"
    from: 0.4; to: 1
    duration: 560; easing.type: Easing.OutBack
  }
  SequentialAnimation {
    id: chargeSheenAnim
    loops: 2
    NumberAnimation {
      target: root; property: "chargeSheen"
      from: 0; to: 1; duration: 850; easing.type: Easing.InOutQuad
    }
    PauseAnimation { duration: 220 }
  }
  readonly property string chargeTitle: batteryDevice && batteryDevice.state === UPowerDeviceState.FullyCharged
    ? strings.t("battery.fullyCharged") : strings.t("battery.charging")
  readonly property string powerSubtitle: {
    var pct = Math.round(root.batteryFraction * 100) + "%"
    var reading = root.batteryReading("time")
    return reading && reading !== "—" ? pct + " · " + reading : pct
  }
  function playChargingArrival() {
    var ms = batteryDevice && batteryDevice.state === UPowerDeviceState.FullyCharged ? 3200 : 4200
    showTakeover("charging", "", chargeTitle, "", batteryFraction, ms)
    // showTakeover declines while the pointer or a menu owns the pill; only
    // play the fill/bolt/sheen when the arrival takeover actually took.
    if (takeover !== "charging") return
    chargeFill = 0
    chargePop = 0.45
    chargeSheen = 0
    chargeFillAnim.restart()
    chargePopAnim.restart()
    chargeSheenAnim.restart()
  }
  onAcOnlineChanged: {
    if (!powerReady || !batteryPresent) return
    if (acOnline === lastAcOnline) return
    lastAcOnline = acOnline
    refreshBattery()
    if (acOnline) playChargingArrival()
    else {
      chargeFill = batteryFraction
      showTakeover("unplugged", "", strings.t("battery.onBattery"), "", batteryFraction, 2400)
    }
  }

  property var batteryInfo: ({})
  property var batteryUsage: ({})
  property var batteryHistory: ({ columns: [], screen: 0, used: 0 })
  property var powerProfiles: []
  property string activePowerProfile: ""

  readonly property string batteryStateDir: {
    var stateHome = Quickshell.env("XDG_STATE_HOME")
    if (!stateHome) stateHome = Quickshell.env("HOME") + "/.local/state"
    return stateHome + "/omarchy/battery"
  }
  FileView {
    id: batteryUsageFile
    path: root.batteryStateDir + "/usage.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var raw = text()
      if (raw.length > 65536) return
      try {
        var parsed = JSON.parse(raw)
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return
        root.batteryUsage = parsed
        root.batteryHistory = BatteryModel.usageSummary(parsed, Math.floor(Date.now() / 1000))
      } catch (e) {
        // Keep the most recent valid history while the file is being replaced.
      }
    }
  }

  Process {
    id: batteryStatusProc
    command: ["omarchy-battery-status", "--shell"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = BatteryModel.parseStatus(text)
        if (Object.keys(parsed).length > 0) root.batteryInfo = parsed
      }
    }
  }
  Process {
    id: powerProfilesProc
    command: ["powerprofilesctl", "list"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.powerProfiles = BatteryModel.parseProfiles(text)
    }
  }
  Process {
    id: activePowerProfileProc
    command: ["powerprofilesctl", "get"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var profile = text.trim()
        if (/^[A-Za-z0-9_-]{1,32}$/.test(profile)) root.activePowerProfile = profile
      }
    }
  }
  Process { id: setPowerProfileProc }
  function refreshBattery() {
    if (batteryPresent && !batteryStatusProc.running) batteryStatusProc.running = true
    if (!powerProfilesProc.running) powerProfilesProc.running = true
    if (!activePowerProfileProc.running) activePowerProfileProc.running = true
    batteryUsageFile.reload()
    batteryHistory = BatteryModel.usageSummary(batteryUsage, Math.floor(Date.now() / 1000))
  }
  function batteryReading(key) {
    return BatteryModel.localizeReading(batteryInfo[key] || "", function(value, decimals) {
      return Commons.I18n.formatNumber(value, decimals)
    })
  }
  function setPowerProfile(profile) {
    if (powerProfiles.indexOf(profile) < 0 || setPowerProfileProc.running) return
    activePowerProfile = profile
    setPowerProfileProc.command = ["omarchy-powerprofiles-set", UPower.onBattery ? "battery" : "ac", profile]
    setPowerProfileProc.running = true
    powerProfileRecheck.restart()
  }
  Timer {
    interval: 30000
    running: root.batteryPageActive
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshBattery()
  }
  Timer { id: powerProfileRecheck; interval: 1500; onTriggered: root.refreshBattery() }
  onBatteryPageActiveChanged: if (batteryPageActive) refreshBattery()

  // ---- Tooltips: hover an item and its name appears under the pill.
  property string tipText: ""
  property string tipPending: ""
  property var tipItem: null
  property real tipCx: 0
  function showTip(text, item) { tipItem = item; tipPending = text; tipTimer.restart() }
  function hideTip(item) { if (tipItem === item) { tipItem = null; tipTimer.stop(); tipText = "" } }
  Timer {
    id: tipTimer
    interval: 280
    onTriggered: {
      if (!root.tipItem) return
      root.tipCx = root.tipItem.mapToItem(win.contentItem, root.tipItem.width / 2, 0).x
      root.tipText = root.tipPending
    }
  }
  onPageChanged: { tipItem = null; tipText = "" }
  onTakeoverChanged: { tipItem = null; tipText = "" }

  // ---- Ambient glow: what the island is currently telling you, in a colour.
  readonly property color glowColor: {
    if (takeover === "notif") return accent
    if (takeover === "caps") return accent
    if (takeover === "charging") return green
    if (takeover === "unplugged") return orange
    if (takeover === "volume" || takeover === "brightness") return fg
    if (takeover === "workspace") return accent
    if (stRec) return urgent
    if (micOn) return orange
    if (camOn) return green
    if (playing) return accent
    return "transparent"
  }
  readonly property real glowStrength: takeover === "unplugged" ? 0.32
    : (takeover !== "" ? 0.55 : (glowColor.a > 0 ? 0.28 : 0))

  // ---- Geometry. The island is a floating pill: a capsule a few pixels below
  //      the screen edge that grows downward when it has something to say.
  // The idle pill keeps the clock, the media pulse/title and the status
  // glyphs; only the battery, Wi-Fi and Bluetooth icons moved to the menus.
  readonly property real compactW: (hasMedia ? 222 : 132) + activeCount * 20
  readonly property real compactH: 32
  readonly property real topGap: 4   // gap between the screen edge and the pill
  // The biggest the hover card gets, whatever the page. The hover zone is
  // sized from these so that it never changes under the cursor (see hitZone).
  readonly property real maxCardW: 460
  readonly property real maxCardH: 246

  // ---- Auto-hide: the pill tucks itself up into the top edge with a few
  //      pixels showing whenever there is nothing to say and something on
  //      screen to cover. It slides back down for a hover on the sliver, any
  //      takeover, an empty desktop (the home page has no windows to cover),
  //      a new screenshot, media starting or a track change. Set "autoHide":
  //      false in this plugin's settings to keep it always out.
  readonly property bool autoHide: !(settings && settings.autoHide === false)
  readonly property real tuckedPeek: 3
  // Forgiving ground around the pill while it is hovered, in pixels.
  readonly property real hoverMargin: 24
  readonly property bool desktopEmpty: {
    var ws = Hyprland.focusedWorkspace
    return !(ws && ws.toplevels && ws.toplevels.values.length > 0)
  }
  // Whether one of the panels the controls card can summon (Wi-Fi, Bluetooth,
  // volume, ...) is open. They keep the pill down while they are: the cursor
  // moves into the panel, and the pill used to tuck away mid-use. The shell's
  // plugin API will not tell a service plugin this, but the panels are windows
  // in this same Quickshell process, so Quickshell.windows shows them: an open
  // one names its owner, and the owner carries the plugin id. Checked at every
  // step, so a shell that builds its panels differently just leaves this
  // false and the pill tucks as before.
  readonly property bool panelOpen: {
    var list = Quickshell.windows ? Quickshell.windows.values : []
    for (var i = 0; i < list.length; i++) {
      var w = list[i]
      if (!w || w.open !== true) continue
      var owner = w.owner
      var id = owner ? String(owner.moduleName || "") : ""
      if (id === "") continue
      for (var j = 0; j < panelCatalog.length; j++)
        if (sameWidget(id, panelCatalog[j].id)) return true
    }
    return false
  }
  readonly property bool tucked: autoHide && !desktopEmpty && takeover === "" && !expanded && !panelOpen

  // Pop out for a moment, then tuck again. A track change, media starting
  // and a fresh screenshot all land here.
  function peekPop(ms) {
    peek = true
    peekTimer.interval = Math.max(1000, ms || 3000)
    peekTimer.restart()
  }
  onPlayingChanged: if (playing && hasMedia) peekPop(3000)

  // New screenshot: omasnap saves into the screenshots dir; a light poll of
  // the newest file notices, and the pill pops for four seconds so the
  // capture is acknowledged before tucking away.
  readonly property string screenshotDir: {
    var env = Quickshell.env("OMARCHY_SCREENSHOT_DIR")
    return env !== undefined && env !== null && String(env) !== ""
      ? String(env) : Quickshell.env("HOME") + "/Pictures/Screenshots"
  }
  property string lastShot: ""
  Process {
    id: shotProc
    command: ["sh", "-c", "ls -t1 \"$1\" 2>/dev/null | head -1", "sh", root.screenshotDir]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.noteShot(text.trim()) }
  }
  function noteShot(name) {
    if (name === "") { lastShot = ""; return }
    var first = lastShot === ""
    var changed = name !== lastShot
    lastShot = name
    if (first || !changed) return
    peekPop(4000)
  }
  Timer { interval: 3000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!shotProc.running) shotProc.running = true }

  readonly property real targetW: {
    if (trayMenuOpen) return maxCardW
    if (takeover === "notif") return notificationActions.length > 1 ? 460
      : (notificationActions.length > 0 ? 420 : 380)
    if (takeover === "volume" || takeover === "brightness") return 260
    if (takeover === "charging" || takeover === "unplugged") return 284
    if (takeover === "workspace") return 130
    if (takeover === "caps") return 200
    if (expanded) return maxCardW
    return compactW
  }
  readonly property real targetH: {
    if (trayMenuOpen) {
      // Fit the menu's own rows so a two-item menu does not open a mostly
      // empty card; long menus stop at maxCardH and scroll inside.
      var rows = trayMenuRows()
      var content = 0
      for (var i = 0; i < rows.length; i++) content += rows[i].isSeparator ? 9 : 28
      return Math.max(132, Math.min(maxCardH, 62 + content + 4))
    }
    if (takeover === "notif") return 64
    if (takeover === "volume" || takeover === "brightness") return 48
    if (takeover === "charging" || takeover === "unplugged") return 58
    if (takeover === "workspace" || takeover === "caps") return 44
    if (settingsMenuOpen) return maxCardH
    if (expanded) return page === 0 ? (hasMedia ? 188 : 140)
      : (page === 1 ? ((root.source !== null ? 168 : 140) + (root.trayRowVisible ? 36 : 0))
      : (page === 2 ? 184 : maxCardH))
    return compactH
  }

  // Root opener for the tray menu the island draws itself. Submenu levels get
  // their own opener (see enterTraySubmenu); this one tracks trayMenuOwner.
  QsMenuOpener { id: trayMenuOpener; menu: root.trayMenuOwner ? root.trayMenuOwner.menu : null }

  // A tray icon, recolouring symbolic art with the island foreground so it
  // stays legible against the body colour (copied from the bar's tray widget).
  component TrayGlyph: Item {
    id: trayGlyph
    required property var icon
    readonly property bool symbolic: root.trayIconSymbolic(icon)
    Image {
      id: trayGlyphImage
      anchors.fill: parent
      fillMode: Image.PreserveAspectFit
      sourceSize.width: 28
      sourceSize.height: 28
      source: String(trayGlyph.icon || "")
      visible: !trayGlyph.symbolic
      layer.enabled: trayGlyph.symbolic
    }
    Rectangle {
      anchors.fill: trayGlyphImage
      color: root.fg
      visible: trayGlyph.symbolic
      layer.enabled: trayGlyph.symbolic
      layer.effect: MultiEffect {
        maskEnabled: true
        maskSource: trayGlyphImage
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
      }
    }
  }

  PanelWindow {
    id: win
    anchors { top: true }
    margins.top: 0
    implicitWidth: 560
    implicitHeight: 300
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "maestro-island"
    // A hidden menu takes the keyboard so Escape can fold it away; the rest of
    // the time the surface asks for no focus and never interrupts typing.
    WlrLayershell.keyboardFocus: (root.settingsMenuOpen || root.trayMenuOpen || root.wifiPromptOpen) ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    // Only the hit zone takes input. Glow and tooltip are visual only.
    mask: Region { item: hitZone }

    // Escape returns from a battery/Wi-Fi/Bluetooth menu to the card.
    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: (root.settingsMenuOpen || root.trayMenuOpen) && !root.wifiPromptOpen
      Keys.onEscapePressed: {
        if (root.wifiPromptOpen) {
          root.closeWifiPrompt()
        } else if (root.trayMenuOpen) {
          if (root.trayMenuDepth > 0) root.leaveTraySubmenu()
          else root.closeTrayMenu()
        } else if (root.settingsContextOpen) {
          root.closeSettingsContext()
        } else {
          root.closeSettingsMenu()
        }
      }
    }

    Item {
      id: hitZone
      // Two shapes. Not hovered: the pill itself plus the sliver of gap above
      // it, following its springs, so a cursor resting at the top edge does not
      // make the pill oscillate between tucked and shown, and one merely resting
      // where a peeking card lands is not read as reaching for it.
      // Hovered: one fixed rectangle the tallest card fits in, with a little
      // ground around it. It follows none of the springs and does not shrink
      // when a swipe swaps a tall card for a short one, so the cursor can
      // neither outrun the card opening under it nor fall out of it mid-swipe.
      // An open hidden menu or a scripted expansion also needs the full
      // rectangle, since neither has to come from a real pointer hover.
      readonly property bool wide: root.hovered || root.settingsMenuOpen || root.trayMenuOpen || root.forcedOpen
      x: wide ? (parent.width - root.maxCardW) / 2 - root.hoverMargin : pill.x
      y: 0
      width: wide ? root.maxCardW + 2 * root.hoverMargin : pill.width
      height: wide ? root.topGap + root.maxCardH + root.hoverMargin : pill.y + pill.height

      // Track the pointer on the window's content item, not on this sibling
      // item: the card's own rows take hover events when they appear under the
      // cursor, and a handler attached to hitZone stops seeing them. The
      // content item is an ancestor of every child, so it always sees the
      // pointer anywhere inside the window's input mask.
      HoverHandler {
        id: islandHover
        Component.onCompleted: parent = win.contentItem
        onHoveredChanged: {
          if (hovered) {
            leaveTimer.stop()
            root.forcedOpen = false
            root.hovered = true
          } else {
            leaveTimer.restart()
          }
        }
      }
    }

    // Glow: a blurred copy of the pill's footprint, behind it.
    Rectangle {
      id: glow
      x: pill.x - 8
      y: pill.y - 6
      width: pill.width + 16
      height: pill.height + 12
      radius: pill.radius + 8
      color: root.glowColor
      opacity: root.glowStrength
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: Style.duration(260); easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: Style.duration(260) } }
      layer.enabled: true
      layer.effect: MultiEffect { blurEnabled: true; blur: 1.0; blurMax: 28 }
    }

    Rectangle {
      id: pill
      anchors.horizontalCenter: parent.horizontalCenter
      // Tucked: the pill rides up past the edge with only the sliver showing.
      y: root.tucked ? root.tuckedPeek - root.compactH : root.topGap
      color: root.bodyColor
      clip: true
      width: root.targetW
      height: root.targetH
      // A capsule while idle; expanded states stay generously rounded.
      radius: Math.min(root.targetH / 2, 28)

      Behavior on y      { NumberAnimation { duration: Style.duration(root.tucked ? 150 : 220); easing.type: Easing.OutCubic } }
      Behavior on width  { SpringAnimation { spring: 3.2; damping: 0.28; epsilon: 0.25 } }
      Behavior on height { SpringAnimation { spring: 3.2; damping: 0.28; epsilon: 0.25 } }
      Behavior on radius { NumberAnimation { duration: Style.duration(260); easing.type: Easing.OutCubic } }

      // Scroll for volume; a sideways two-finger swipe turns the page (right = system info,
      // left = back); middle-click mutes. Touchpads send many tiny events, so both axes
      // are accumulated, and one swipe turns one page however long it coasts.
      property real hAcc: 0
      property real vAcc: 0
      property bool swiped: false
      // Two handlers, one per wheel axis: WheelHandler's orientation
      // defaults to vertical, so a single handler never sees the events a
      // two-finger sideways swipe sends -- the page turn simply never ran.
      WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        orientation: Qt.Horizontal
        onWheel: function(event) {
          gestureEnd.restart()
          if (pill.swiped || root.takeover !== "" || root.settingsMenuOpen || root.trayMenuOpen) return
          pill.hAcc += event.angleDelta.x
          if (Math.abs(pill.hAcc) >= 60) {
            // Qt reports a swipe to the right as a negative x delta.
            root.page = pill.hAcc < 0 ? (root.page + 1) % root.pageCount
              : (root.page + root.pageCount - 1) % root.pageCount
            pill.swiped = true
            pill.hAcc = 0
          }
        }
      }
      WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        orientation: Qt.Vertical
        onWheel: function(event) {
          var dy = event.angleDelta.y
          gestureEnd.restart()
          // Shift + scroll turns the page for touchpads that send no
          // sideways events at all.
          if ((event.modifiers & Qt.ShiftModifier) && dy !== 0 && !pill.swiped && !root.settingsMenuOpen && !root.trayMenuOpen) {
            pill.hAcc += dy
            if (Math.abs(pill.hAcc) >= 60) {
              root.page = pill.hAcc < 0 ? (root.page + 1) % root.pageCount
                : (root.page + root.pageCount - 1) % root.pageCount
              pill.swiped = true
              pill.hAcc = 0
            }
            return
          }
          pill.vAcc += dy
          while (Math.abs(pill.vAcc) >= 120) {
            // A menu owns the wheel: its own Flickable list scrolls instead of
            // the system volume.
            if (root.settingsMenuOpen || root.trayMenuOpen) { pill.vAcc = 0; return }
            root.scrollVolume(pill.vAcc)
            pill.vAcc -= pill.vAcc > 0 ? 120 : -120
          }
        }
      }
      // Click-and-drag sideways works on every touchpad: drag left for the next page.
      DragHandler {
        target: null
        acceptedButtons: Qt.LeftButton
        xAxis.enabled: true
        yAxis.enabled: false
        onTranslationChanged: {
          if (!active || pill.dragged || !root.expanded || root.takeover !== "" || root.settingsMenuOpen || root.trayMenuOpen
              || Math.abs(translation.x) < 40) return
          root.page = translation.x < 0 ? (root.page + 1) % root.pageCount
            : (root.page + root.pageCount - 1) % root.pageCount
          pill.dragged = true
        }
        onActiveChanged: if (!active) pill.dragged = false
      }
      property bool dragged: false
      // The gesture is over once the events stop.
      Timer { id: gestureEnd; interval: 220; onTriggered: { pill.swiped = false; pill.hAcc = 0; pill.vAcc = 0 } }
      TapHandler {
        acceptedButtons: Qt.MiddleButton
        onTapped: Quickshell.execDetached(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
      }

      SystemClock { id: clock; precision: SystemClock.Seconds }
      readonly property font baseFont: Qt.font({ family: Style.font.family, pixelSize: 13, bold: true })

      // Everything visible lives inside the pill itself.
      Item {
        id: view
        anchors.fill: parent
        readonly property bool idle: root.takeover === "" && !root.expanded
        readonly property bool cardsHidden: root.settingsMenuOpen || root.trayMenuOpen
        readonly property bool card0: root.takeover === "" && root.expanded && !cardsHidden && root.page === 0
        readonly property bool card1: root.takeover === "" && root.expanded && !cardsHidden && root.page === 1
        readonly property bool card2: root.takeover === "" && root.expanded && !cardsHidden && root.page === 2
        readonly property bool card3: root.takeover === "" && root.expanded && !cardsHidden && root.page === 3

        // ---- Compact: clock, media and the always-on status glyphs. Battery,
        //      Wi-Fi and Bluetooth are deliberately absent; they live in the
        //      hidden menus, opened from the expanded card.
        Row {
          anchors.centerIn: parent
          spacing: 10
          opacity: view.idle ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

          // Audio visualizer: animated bars while playing, still bars when paused.
          Item {
            visible: root.hasMedia
            width: 16; height: 14
            anchors.verticalCenter: parent.verticalCenter
            Repeater {
              model: [380, 520, 440, 600]
              delegate: Rectangle {
                required property int modelData
                required property int index
                x: index * 4.5
                width: 3; radius: 1.5
                anchors.verticalCenter: parent.verticalCenter
                color: root.playing ? root.green : root.dim
                height: 4
                SequentialAnimation on height {
                  running: root.playing && view.idle
                  loops: Animation.Infinite
                  NumberAnimation { to: 14; duration: modelData; easing.type: Easing.InOutSine }
                  NumberAnimation { to: 3; duration: modelData * 0.9; easing.type: Easing.InOutSine }
                }
              }
            }
          }
          Text {
            text: Qt.formatTime(clock.date, "h:mm AP")
            textFormat: Text.PlainText
            color: root.fg; font: pill.baseFont
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            visible: root.hasMedia
            width: 90
            text: root.hasMedia ? root.player.trackTitle : ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: root.dim; font.family: Style.font.family; font.pixelSize: 12
            anchors.verticalCenter: parent.verticalCenter
          }
          // Only what is currently on: quiet when nothing is.
          Repeater {
            model: root.privacyItems.filter(function(i) { return i.on })
            delegate: Text {
              required property var modelData
              text: modelData.glyph; textFormat: Text.PlainText
              color: modelData.tint
              font.family: Style.font.family; font.pixelSize: 13
              anchors.verticalCenter: parent.verticalCenter
            }
          }
          Repeater {
            model: root.statusItems.filter(function(i) { return i.on })
            delegate: Text {
              required property var modelData
              text: modelData.glyph; textFormat: Text.PlainText
              color: modelData.urgent ? root.urgent : root.dim
              font.family: Style.font.family; font.pixelSize: 13
              anchors.verticalCenter: parent.verticalCenter
            }
          }
        }

        // ---- Notification takeover
        Row {
          anchors { fill: parent; leftMargin: 18; rightMargin: 14 }
          spacing: 12
          opacity: root.takeover === "notif" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          Rectangle {
            width: 36; height: 36; radius: 10; color: root.chip
            anchors.verticalCenter: parent.verticalCenter
            Text {
              visible: root.notificationIconSource === ""
              anchors.centerIn: parent
              text: root.tAppName ? root.tAppName.charAt(0).toUpperCase() : "󰂚"
              textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 16; font.bold: true
            }
            Image {
              anchors.centerIn: parent
              width: 22; height: 22
              source: root.notificationIconSource
              sourceSize: Qt.size(44, 44)
              fillMode: Image.PreserveAspectFit
              visible: status === Image.Ready
              smooth: true
            }
          }
          Column {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - (root.notificationActions.length > 2 ? 300
              : (root.notificationActions.length === 2 ? 246
              : (root.notificationActions.length === 1 ? 170 : 88)))
            spacing: 1
            Text {
              width: parent.width
              text: root.tTitle; textFormat: Text.PlainText; elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family; font.pixelSize: 14; font.bold: true
            }
            Text {
              width: parent.width
              text: root.tBody; textFormat: Text.PlainText; elide: Text.ElideRight
              color: root.dim; font.family: Style.font.family; font.pixelSize: 12
            }
            // A handler, not an anchored MouseArea: a Column cannot lay out a
            // child that fills it, and Qt then refuses to size the column.
            TapHandler {
              onTapped: root.invokeNotification(0)
            }
          }
          Row {
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6
            Repeater {
              model: root.notificationActions.slice(0, 2)
              delegate: Rectangle {
                required property var modelData
                width: Math.min(76, Math.max(48, actionText.implicitWidth + 18))
                height: 28; radius: 14
                color: notificationActionArea.pressed ? Qt.darker(root.accent, 1.4) : root.accent
                Text {
                  id: actionText
                  anchors.centerIn: parent
                  width: parent.width - 12
                  horizontalAlignment: Text.AlignHCenter
                  text: modelData.label; textFormat: Text.PlainText
                  elide: Text.ElideRight
                  color: "#000000"; font.family: Style.font.family; font.pixelSize: 10; font.bold: true
                }
                MouseArea {
                  id: notificationActionArea
                  anchors.fill: parent
                  onClicked: root.invokeNotification(modelData.index)
                }
              }
            }
            Rectangle {
              visible: root.notificationActions.length > 2
              width: 48; height: 28; radius: 14
              color: moreActionsArea.pressed ? root.chip : "transparent"
              border.width: 1
              border.color: root.dim
              Text {
                anchors.centerIn: parent
                text: strings.t("notifications.more"); textFormat: Text.PlainText
                color: root.fg; font.family: Style.font.family; font.pixelSize: 10
              }
              MouseArea {
                id: moreActionsArea
                anchors.fill: parent
                onClicked: root.openNotificationActions()
              }
            }
            Rectangle {
              width: 28; height: 28; radius: 14
              color: closeArea.pressed ? root.chip : "transparent"
              Text {
                anchors.centerIn: parent
                text: "󰅖"; textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 14
              }
              MouseArea { id: closeArea; anchors.fill: parent; onClicked: root.dismissNotification() }
            }
          }
        }

        // ---- Volume / brightness takeover
        Row {
          anchors { fill: parent; leftMargin: 20; rightMargin: 20 }
          spacing: 12
          opacity: root.takeover === "volume" || root.takeover === "brightness" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(140) } }
          Text {
            width: 24
            anchors.verticalCenter: parent.verticalCenter
            text: root.tIcon; textFormat: Text.PlainText
            color: root.fg; font.family: Style.font.family; font.pixelSize: 20
          }
          Rectangle {
            width: parent.width - 24 - 48 - 24; height: 6; radius: 3
            anchors.verticalCenter: parent.verticalCenter
            color: root.chip
            Rectangle {
              height: parent.height; radius: 3; color: root.fg
              width: parent.width * root.tValue
              Behavior on width { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
            }
          }
          Text {
            width: 48
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: root.tTitle; textFormat: Text.PlainText
            color: root.fg; font: pill.baseFont
          }
        }

        // ---- Workspace / caps lock flash
        Row {
          anchors.centerIn: parent
          spacing: 10
          opacity: root.takeover === "workspace" || root.takeover === "caps" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
          Text {
            text: root.tIcon; textFormat: Text.PlainText
            color: root.takeover === "caps" ? root.accent : root.dim
            font.family: Style.font.family; font.pixelSize: 18
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            text: root.tTitle; textFormat: Text.PlainText
            color: root.fg; font.family: Style.font.family
            font.pixelSize: root.takeover === "caps" ? 15 : 22; font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---- Charger arrival: the battery fills green, a bolt pops in and a
        //      light sweeps across it, so plugging in is announced even though
        //      the bar's own power widget stays silent.
        Item {
          anchors.fill: parent
          opacity: root.takeover === "charging" || root.takeover === "unplugged" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(140) } }

          Row {
            anchors.centerIn: parent
            spacing: 14
            scale: root.takeover === "charging" ? 1 : 0.94
            Behavior on scale { SpringAnimation { spring: 4.4; damping: 0.45; epsilon: 0.01 } }

            // Battery outline with a fill that rises to the current level.
            Item {
              width: 66; height: 32
              anchors.verticalCenter: parent.verticalCenter

              Rectangle {
                x: 62; y: 9; width: 4; height: 14; radius: 2
                color: root.takeover === "charging" ? root.green : root.dim
              }

              // A soft green bloom, breathing while it charges.
              Rectangle {
                anchors.centerIn: battBody
                width: 74; height: 42; radius: 21
                color: Qt.rgba(root.green.r, root.green.g, root.green.b, 0.16)
                visible: root.takeover === "charging"
                SequentialAnimation on scale {
                  running: root.takeover === "charging"
                  loops: Animation.Infinite
                  NumberAnimation { to: 1.12; duration: 1100; easing.type: Easing.InOutSine }
                  NumberAnimation { to: 1.0; duration: 1100; easing.type: Easing.InOutSine }
                }
              }

              Rectangle {
                id: battBody
                width: 62; height: 32; radius: 9
                color: "transparent"
                border.width: 2
                border.color: root.takeover === "charging" ? root.green : root.dim
              }

              Rectangle {
                id: battClip
                x: 3; y: 3; width: 56; height: 26; radius: 6
                color: "transparent"
                clip: true

                Rectangle {
                  height: parent.height; radius: 4
                  width: parent.width * root.chargeFill
                  color: root.takeover === "charging" ? root.green : root.orange

                  Rectangle {
                    visible: root.takeover === "charging"
                    width: 18; height: parent.height; radius: 4
                    x: root.chargeSheen * (battClip.width + 18) - 18
                    color: Qt.rgba(1, 1, 1, 0.20)
                  }
                }
              }

              Canvas {
                visible: root.takeover === "charging"
                width: 18; height: 22
                anchors.centerIn: battBody
                scale: root.chargePop
                onPaint: {
                  var ctx = getContext("2d")
                  ctx.reset()
                  ctx.beginPath()
                  ctx.moveTo(11, 0)
                  ctx.lineTo(2, 12)
                  ctx.lineTo(8, 12)
                  ctx.lineTo(6, 22)
                  ctx.lineTo(16, 9)
                  ctx.lineTo(10, 9)
                  ctx.closePath()
                  ctx.fillStyle = "#ffffff"
                  ctx.fill()
                }
              }
            }

            Column {
              anchors.verticalCenter: parent.verticalCenter
              spacing: 1
              Text {
                text: root.takeover === "charging" ? root.chargeTitle : strings.t("battery.onBattery")
                textFormat: Text.PlainText
                color: root.takeover === "charging" ? root.green : root.fg
                font.family: Style.font.family
                font.pixelSize: 15; font.bold: true
              }
              Text {
                text: root.powerSubtitle
                textFormat: Text.PlainText
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: 12
              }
            }
          }
        }

        // ================= Hover card, page 0: now playing + status =================

        // Media: art, title, controls
        Item {
          x: 16; y: 14; width: parent.width - 32; height: 80
          opacity: view.card0 && root.hasMedia ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }

          Rectangle {
            id: art
            width: 80; height: 80; radius: 14; color: root.chip; clip: true
            Image {
              anchors.fill: parent
              source: root.hasMedia ? (root.player.trackArtUrl || "") : ""
              fillMode: Image.PreserveAspectCrop
              asynchronous: true
            }
          }
          Column {
            anchors { left: art.right; leftMargin: 14; right: parent.right; rightMargin: 112; top: parent.top }
            spacing: 2
            Text {
              width: parent.width
              text: root.hasMedia ? root.player.trackTitle : ""
              textFormat: Text.PlainText; elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family; font.pixelSize: 15; font.bold: true
            }
            Text {
              width: parent.width
              text: root.hasMedia ? root.player.trackArtist : ""
              textFormat: Text.PlainText; elide: Text.ElideRight
              color: root.dim; font.family: Style.font.family; font.pixelSize: 12
            }
          }
          Row {
            anchors { left: art.right; leftMargin: 14; bottom: parent.bottom }
            spacing: 22
            Repeater {
              model: ["prev", "toggle", "next"]
              delegate: Text {
                required property string modelData
                text: modelData === "prev" ? "󰒮" : (modelData === "next" ? "󰒭" : (root.playing ? "󰏤" : "󰐊"))
                textFormat: Text.PlainText
                color: ma.pressed ? root.dim : root.fg
                font.family: Style.font.family; font.pixelSize: 24
                scale: ma.pressed ? 0.9 : 1
                Behavior on scale { NumberAnimation { duration: Style.duration(90) } }
                MouseArea {
                  id: ma
                  anchors.fill: parent; anchors.margins: -6
                  hoverEnabled: true
                  onEntered: root.showTip(modelData === "prev" ? "Previous" : (modelData === "next" ? "Next" : (root.playing ? "Pause" : "Play")), parent)
                  onExited: root.hideTip(parent)
                  onClicked: {
                    var p = root.player
                    if (!p) return
                    if (modelData === "prev") p.previous()
                    else if (modelData === "next") p.next()
                    else p.togglePlaying()
                  }
                }
              }
            }
          }
        }

        // Seek bar with timestamps; click to seek where the player allows it.
        Item {
          x: 18; y: 102; width: parent.width - 36; height: 20
          opacity: view.card0 && root.hasMedia && root.len > 0 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
          Text {
            id: posText
            anchors.verticalCenter: parent.verticalCenter
            text: root.fmt(root.pos); textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 10
          }
          Text {
            id: lenText
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            text: root.fmt(root.len); textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 10
          }
          Rectangle {
            id: track
            anchors { left: posText.right; right: lenText.left; leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
            height: 4; radius: 2; color: root.chip
            Rectangle {
              height: parent.height; radius: 2; color: root.fg
              width: root.len > 0 ? parent.width * Math.min(1, root.pos / root.len) : 0
              Behavior on width { NumberAnimation { duration: Style.duration(300); easing.type: Easing.Linear } }
            }
            MouseArea {
              anchors.fill: parent; anchors.topMargin: -8; anchors.bottomMargin: -8
              hoverEnabled: true
              onEntered: root.showTip("Seek", parent)
              onExited: root.hideTip(parent)
              onClicked: function(mouse) {
                var p = root.player
                if (p && p.canSeek && p.positionSupported && root.len > 0) {
                  p.position = root.len * Math.max(0, Math.min(1, mouse.x / width))
                  root.syncPosition()
                }
              }
            }
          }
        }

        // Clock card when nothing is playing
        Column {
          x: 0; y: 18; width: parent.width
          spacing: 2
          opacity: view.card0 && !root.hasMedia ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Qt.formatTime(clock.date, "h:mm:ss AP")
            textFormat: Text.PlainText
            color: root.fg; font.family: Style.font.family; font.pixelSize: 26; font.bold: true
          }
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Qt.formatDate(clock.date, "dddd, d MMMM")
            textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 13
          }
        }

        // Footer: status toggles on the left, weather and world clocks on the right.
        Item {
          anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: 18; rightMargin: 18; bottomMargin: 20 }
          height: 26
          opacity: view.card0 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(220) } }

          Row {
            spacing: 2
            anchors.verticalCenter: parent.verticalCenter
            Repeater {
              model: root.statusItems
              delegate: Rectangle {
                required property var modelData
                width: 24; height: 24; radius: 12
                color: modelData.on ? (modelData.urgent ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.25) : root.chip) : "transparent"
                Text {
                  anchors.centerIn: parent
                  text: modelData.glyph; textFormat: Text.PlainText
                  color: modelData.on ? (modelData.urgent ? root.urgent : root.fg) : Qt.rgba(root.dim.r, root.dim.g, root.dim.b, 0.55)
                  font.family: Style.font.family; font.pixelSize: 13
                }
                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  onEntered: root.showTip(modelData.label + (modelData.on ? " · on" : " · off"), parent)
                  onExited: root.hideTip(parent)
                  onClicked: root.pressStatus(modelData.kind)
                }
              }
            }
          }

          Text {
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            textFormat: Text.PlainText
            MouseArea { anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton; onEntered: root.showTip("Weather and world clocks", parent); onExited: root.hideTip(parent) }
            color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            text: {
              var parts = []
              if (root.weatherEnabled && root.weather !== "") parts.push(root.weather)
              for (var i = 0; i < root.clocks.length && i < root.cityNames.length; i++)
                parts.push(root.cityNames[i] + " " + root.clocks[i])
              return parts.join("   ")
            }
          }
        }

        // ================= Hover card, page 1: controls =================

        // Quick controls: volume and brightness. Battery, Wi-Fi and Bluetooth
        // are reached from the shortcuts on the first card, so they are not
        // repeated here.
        Column {
          x: 16; y: 14; width: parent.width - 32
          spacing: 6
          opacity: view.card1 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }

          // Volume: drag to set, click the glyph or right-click the track to mute
          Item {
            width: parent.width; height: 30
            Text {
              x: 0; width: 22
              anchors.verticalCenter: parent.verticalCenter
              text: root.volGlyph(); textFormat: Text.PlainText
              color: root.muted ? root.dim : root.fg
              font.family: Style.font.family; font.pixelSize: 15
              MouseArea { anchors.fill: parent; onClicked: root.toggleMute() }
            }
            Text {
              x: 30; width: 108
              anchors.verticalCenter: parent.verticalCenter
              text: "Output"; textFormat: Text.PlainText
              elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family; font.pixelSize: 12
            }
            Ui.PanelSlider {
              x: 152; width: parent.width - 220
              anchors.verticalCenter: parent.verticalCenter
              value: Math.max(0, root.vol)
              fillColor: root.fg; knobColor: root.fg; trackColor: root.chip
              onMoved: function(v) { if (root.sink && root.sink.audio) root.sink.audio.volume = v }
              onRightClicked: root.toggleMute()
            }
            Text {
              width: 40; horizontalAlignment: Text.AlignRight
              anchors { right: parent.right; rightMargin: 30; verticalCenter: parent.verticalCenter }
              text: root.muted ? "Muted" : Math.round(Math.max(0, root.vol) * 100) + "%"
              textFormat: Text.PlainText
              color: root.muted ? root.dim : root.fg
              font.family: Style.font.family; font.pixelSize: 12
            }
            Rectangle {
              width: 24; height: 24; radius: 12
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              visible: root.hasBarEntry("omarchy.audio")
              color: vfa.pressed ? root.accent : root.chip
              Text {
                anchors.centerIn: parent
                text: "󰅂"; textFormat: Text.PlainText
                color: vfa.pressed ? "#000000" : root.fg
                font.family: Style.font.family; font.pixelSize: 13
              }
              MouseArea {
                id: vfa
                anchors.fill: parent
                hoverEnabled: true
                onEntered: root.showTip("Open audio panel", parent)
                onExited: root.hideTip(parent)
                onClicked: root.openPanel("omarchy.audio")
              }
            }
          }

          // Microphone: the capture source's level and mute. This is separate
          // from the privacy glyph that says an app is recording.
          Item {
            visible: root.source !== null
            width: parent.width; height: visible ? 30 : 0
            Text {
              x: 0; width: 22
              anchors.verticalCenter: parent.verticalCenter
              text: root.micMuted ? "󰍭" : "󰍬"; textFormat: Text.PlainText
              color: root.micMuted ? root.dim : root.fg
              font.family: Style.font.family; font.pixelSize: 15
              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                onEntered: root.showTip(root.micMuted ? "Unmute microphone" : "Mute microphone", parent)
                onExited: root.hideTip(parent)
                onClicked: root.toggleMicMute()
              }
            }
            Text {
              x: 30; width: 108
              anchors.verticalCenter: parent.verticalCenter
              text: "Microphone"; textFormat: Text.PlainText
              elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family; font.pixelSize: 12
            }
            Ui.PanelSlider {
              x: 152; width: parent.width - 220
              anchors.verticalCenter: parent.verticalCenter
              value: Math.max(0, root.micVol)
              fillColor: root.fg; knobColor: root.fg; trackColor: root.chip
              onMoved: function(v) { if (root.source && root.source.audio) root.source.audio.volume = v }
              onRightClicked: root.toggleMicMute()
            }
            Text {
              width: 40; horizontalAlignment: Text.AlignRight
              anchors { right: parent.right; rightMargin: 30; verticalCenter: parent.verticalCenter }
              text: root.micMuted ? "Muted" : Math.round(Math.max(0, root.micVol) * 100) + "%"
              textFormat: Text.PlainText
              color: root.micMuted ? root.dim : root.fg
              font.family: Style.font.family; font.pixelSize: 12
            }
            Rectangle {
              width: 24; height: 24; radius: 12
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              visible: root.hasBarEntry("omarchy.audio")
              color: micfa.pressed ? root.accent : root.chip
              Text {
                anchors.centerIn: parent
                text: "󰅂"; textFormat: Text.PlainText
                color: micfa.pressed ? "#000000" : root.fg
                font.family: Style.font.family; font.pixelSize: 13
              }
              MouseArea {
                id: micfa
                anchors.fill: parent
                hoverEnabled: true
                onEntered: root.showTip("Open audio panel", parent)
                onExited: root.hideTip(parent)
                onClicked: root.openPanel("omarchy.audio")
              }
            }
          }

          // Brightness: written on release, since the CLI races the driver
          Item {
            visible: root.brightnessAvailable
            width: parent.width; height: visible ? 30 : 0
            Text {
              x: 0; width: 22
              anchors.verticalCenter: parent.verticalCenter
              text: "󰃠"; textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 15
            }
            Text {
              x: 30; width: 108
              anchors.verticalCenter: parent.verticalCenter
              text: "Display"; textFormat: Text.PlainText
              elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family; font.pixelSize: 12
            }
            Ui.PanelSlider {
              x: 152; width: parent.width - 220
              anchors.verticalCenter: parent.verticalCenter
              value: Math.max(0, root.brightVal)
              step: 0.01
              fillColor: root.fg; knobColor: root.fg; trackColor: root.chip
              onReleased: function(v) {
                Quickshell.execDetached(["omarchy-brightness-display", "--no-osd", Math.round(v * 100) + "%"])
              }
            }
            Text {
              width: 40; horizontalAlignment: Text.AlignRight
              anchors { right: parent.right; rightMargin: 30; verticalCenter: parent.verticalCenter }
              text: Math.round(Math.max(0, root.brightVal) * 100) + "%"
              textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 12
            }
            Rectangle {
              width: 24; height: 24; radius: 12
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              visible: root.hasBarEntry("omarchy.monitor")
              color: mfa.pressed ? root.accent : root.chip
              Text {
                anchors.centerIn: parent
                text: "󰅂"; textFormat: Text.PlainText
                color: mfa.pressed ? "#000000" : root.fg
                font.family: Style.font.family; font.pixelSize: 13
              }
              MouseArea {
                id: mfa
                anchors.fill: parent
                hoverEnabled: true
                onEntered: root.showTip("Open display panel", parent)
                onExited: root.hideTip(parent)
                onClicked: root.openPanel("omarchy.monitor")
              }
            }
          }

          // Panels without a native row stay as chips
          Row {
            spacing: 8
            visible: root.footerPanels.length > 0
            Repeater {
              model: root.footerPanels
              delegate: Rectangle {
                required property var modelData
                width: 26; height: 26; radius: 13
                color: ppa.pressed ? root.accent : root.chip
                Text {
                  anchors.centerIn: parent
                  text: modelData.glyph; textFormat: Text.PlainText
                  color: ppa.pressed ? "#000000" : root.fg
                  font.family: Style.font.family; font.pixelSize: 14
                }
                MouseArea {
                  id: ppa
                  anchors.fill: parent
                  hoverEnabled: true
                  onEntered: root.showTip(modelData.label + " panel", parent)
                  onExited: root.hideTip(parent)
                  onClicked: root.openPanel(modelData.id)
                }
              }
            }
          }

          // System tray: one chip per running app. Left click runs the app's
          // primary action, middle click its secondary, right click opens the
          // app's own D-Bus menu inside the island. Apps that publish only a
          // menu (onlyMenu) open it on a plain click too.
          Item {
            visible: root.trayRowVisible
            width: parent.width; height: visible ? 28 : 0

            Text {
              id: trayCaption
              anchors.verticalCenter: parent.verticalCenter
              text: "Apps"; textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }

            Row {
              anchors {
                left: trayCaption.right; leftMargin: 12
                right: parent.right; verticalCenter: parent.verticalCenter
              }
              spacing: 6
              Repeater {
                model: root.trayVisibleItems
                delegate: Rectangle {
                  required property var modelData
                  width: 28; height: 28; radius: 8
                  color: trayChip.containsMouse ? root.chip : "transparent"
                  Behavior on color { ColorAnimation { duration: Style.duration(90) } }
                  TrayGlyph {
                    anchors.centerIn: parent
                    width: 17; height: 17
                    icon: modelData.icon
                  }
                  MouseArea {
                    id: trayChip
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: root.showTip(root.trayLabel(modelData), parent)
                    onExited: root.hideTip(parent)
                    onPressed: function(mouse) {
                      if (mouse.button === Qt.RightButton) {
                        root.openTrayMenu(modelData)
                        mouse.accepted = true
                      }
                    }
                    onClicked: function(mouse) {
                      if (mouse.button === Qt.RightButton) mouse.accepted = true
                      else root.pressTrayItem(modelData, mouse.button)
                    }
                  }
                }
              }
              // More apps than fit: point at the bar's own tray drawer rather
              // than hiding the overflow silently.
              Rectangle {
                visible: root.trayOverflow > 0
                width: 28; height: 28; radius: 8
                color: overflowMouse.containsMouse ? root.chip : "transparent"
                Text {
                  anchors.centerIn: parent
                  text: "+" + root.trayOverflow; textFormat: Text.PlainText
                  color: root.dim; font.family: Style.font.family; font.pixelSize: 10
                }
                MouseArea {
                  id: overflowMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  onEntered: root.showTip("More tray apps in the bar", parent)
                  onExited: root.hideTip(parent)
                }
              }
            }
          }
        }

        // ================= Hover card, page 2: quick launch + system glance =================

        Row {
          x: 0; y: 16; width: parent.width
          spacing: 14
          leftPadding: (parent.width - (6 * 40 + 5 * 14)) / 2
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
          Repeater {
            model: [
              { g: "󰹑", n: "Screenshot", c: ["omarchy", "capture", "screenshot"] },
              { g: "󰈊", n: "Color picker", c: ["hyprpicker", "-a"] },
              { g: "󰅌", n: "Clipboard history", c: ["omarchy", "menu", "clipboard"] },
              { g: "󰞅", n: "Emoji picker", c: ["omarchy", "menu", "emoji"] },
              { g: "󰊄", n: "Copy text from screen", c: ["omarchy", "capture", "text"] },
              { g: "󰌾", n: "Lock screen", c: ["omarchy", "system", "lock"] }
            ]
            delegate: Rectangle {
              required property var modelData
              width: 40; height: 40; radius: 20
              color: qa.pressed ? root.accent : root.chip
              scale: qa.pressed ? 0.92 : 1
              Behavior on scale { NumberAnimation { duration: Style.duration(90) } }
              Text {
                anchors.centerIn: parent
                text: modelData.g; textFormat: Text.PlainText
                color: qa.pressed ? "#000000" : root.fg
                font.family: Style.font.family; font.pixelSize: 18
              }
              MouseArea {
                id: qa
                anchors.fill: parent
                hoverEnabled: true
                onEntered: root.showTip(modelData.n, parent)
                onExited: root.hideTip(parent)
                onClicked: root.launch(modelData.c)
              }
            }
          }
        }

        // System glance: CPU sparkline, memory bar, network rates.
        Row {
          x: 18; y: 72; width: parent.width - 36; height: 52
          spacing: 14
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }

          Item {
            width: (parent.width - 28) / 3; height: parent.height
            Text {
              text: "CPU"; textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }
            Text {
              anchors.right: parent.right
              text: Math.round(root.cpuNow * 100) + "%"; textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 11; font.bold: true
            }
            Row {
              anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
              height: 32
              spacing: 1
              Repeater {
                model: root.histLen
                delegate: Rectangle {
                  required property int index
                  readonly property real v: {
                    var i = index - (root.histLen - root.cpuHist.length)
                    return i >= 0 ? root.cpuHist[i] : 0
                  }
                  width: (parent.width - (root.histLen - 1)) / root.histLen
                  height: Math.max(2, v * 32)
                  anchors.bottom: parent.bottom
                  radius: 1
                  color: v > 0.8 ? root.urgent : root.accent
                  opacity: v > 0 ? 1 : 0.25
                }
              }
            }
          }

          Item {
            width: (parent.width - 28) / 3; height: parent.height
            Text {
              text: "RAM"; textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }
            Text {
              anchors.right: parent.right
              text: root.memNow + "%"; textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 11; font.bold: true
            }
            Rectangle {
              anchors { left: parent.left; right: parent.right; bottom: parent.bottom; bottomMargin: 12 }
              height: 8; radius: 4; color: root.chip
              Rectangle {
                height: parent.height; radius: 4
                color: root.memNow > 85 ? root.urgent : root.accent
                width: parent.width * root.memNow / 100
                Behavior on width { NumberAnimation { duration: Style.duration(300); easing.type: Easing.OutCubic } }
              }
            }
          }

          Item {
            width: (parent.width - 28) / 3; height: parent.height
            Text {
              text: "NET"; textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }
            Column {
              anchors { right: parent.right; bottom: parent.bottom }
              spacing: 3
              Text {
                anchors.right: parent.right
                text: "↓ " + root.rate(root.rxRate); textFormat: Text.PlainText
                color: root.fg; font.family: Style.font.family; font.pixelSize: 11
              }
              Text {
                anchors.right: parent.right
                text: "↑ " + root.rate(root.txRate); textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 11
              }
            }
          }
        }

        // Opacity: drag to change how see-through the pill is; saved to shell.json on release.
        Row {
          x: 18; y: 134; width: parent.width - 36; height: 20
          spacing: 10
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
          Text {
            id: opLabel
            anchors.verticalCenter: parent.verticalCenter
            text: "Opacity"; textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 10
          }
          Item {
            id: opTrack
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - opLabel.width - opValue.width - 20; height: 20
            readonly property real lo: 0.3
            readonly property real frac: (root.bodyOpacity - lo) / (1 - lo)
            Rectangle {
              anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
              height: 4; radius: 2; color: root.chip
              Rectangle { width: parent.width * Math.max(0, Math.min(1, opTrack.frac)); height: parent.height; radius: 2; color: root.fg }
            }
            Rectangle {
              x: opTrack.width * Math.max(0, Math.min(1, opTrack.frac)) - width / 2
              anchors.verticalCenter: parent.verticalCenter
              width: 12; height: 12; radius: 6; color: root.fg
              scale: opMouse.pressed ? 1.15 : 1
              Behavior on scale { NumberAnimation { duration: Style.duration(90) } }
            }
            MouseArea {
              id: opMouse
              anchors.fill: parent
              hoverEnabled: true
              function setFrom(mx) {
                var f = Math.max(0, Math.min(1, mx / opTrack.width))
                root.dragOpacity = opTrack.lo + f * (1 - opTrack.lo)
              }
              onEntered: root.showTip("Pill opacity", opTrack)
              onExited: root.hideTip(opTrack)
              onPressed: function(m) { setFrom(m.x) }
              onPositionChanged: function(m) { if (pressed) setFrom(m.x) }
              onReleased: if (root.dragOpacity >= 0) root.saveOpacity(root.dragOpacity)
              onCanceled: if (root.dragOpacity >= 0) root.saveOpacity(root.dragOpacity)
            }
          }
          Text {
            id: opValue
            anchors.verticalCenter: parent.verticalCenter
            width: 30; horizontalAlignment: Text.AlignRight
            text: Math.round(root.bodyOpacity * 100) + "%"; textFormat: Text.PlainText
            color: root.fg; font.family: Style.font.family; font.pixelSize: 11
          }
        }

        // One hidden settings menu, opened by the Island's battery, Wi-Fi or
        // Bluetooth controls. It is deliberately outside the page carousel:
        // each icon opens its own section, and the close button or a click on
        // the same icon folds it away again.
        Item {
          id: settingsMenuRoot
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: root.settingsMenuOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }

          // Header: icon · title/status on the left, the live reading or
          // radio switch and the close button pinned to the right edge.
          Item {
            x: 18; y: 14; width: parent.width - 36; height: 34

            Text {
              id: settingsGlyphText
              anchors { left: parent.left; verticalCenter: parent.verticalCenter }
              text: root.settingsGlyph; textFormat: Text.PlainText
              color: root.fg; font.family: Style.font.family; font.pixelSize: 23
            }
            Row {
              id: settingsHeaderActions
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              spacing: 10
              Text {
                visible: root.settingsFocus === "battery"
                text: root.batteryPresent ? Commons.I18n.formatNumber(Math.round(root.batteryFraction * 100)) + "%" : "—"
                textFormat: Text.PlainText
                color: root.fg; font.family: Style.font.family; font.pixelSize: 22; font.bold: true
                anchors.verticalCenter: parent.verticalCenter
              }
              Ui.ToggleSwitch {
                visible: root.settingsFocus === "wifi" ? root.wifiTogglable
                  : (root.settingsFocus === "bluetooth" && root.btAdapter !== null)
                anchors.verticalCenter: parent.verticalCenter
                checked: root.settingsFocus === "wifi"
                  ? (root.wifiTogglable && Networking.wifiEnabled)
                  : (root.btAdapter !== null && root.btAdapter.enabled)
                onToggled: {
                  if (root.settingsFocus === "wifi") root.toggleWifiRadio()
                  else if (root.settingsFocus === "bluetooth") root.toggleBluetoothRadio()
                }
                foreground: root.fg; accent: root.accent
                trackHeight: 20
              }
              Rectangle {
                width: 24; height: 24; radius: 12
                anchors.verticalCenter: parent.verticalCenter
                color: closeSettingsArea.pressed ? root.chip : "transparent"
                Text {
                  anchors.centerIn: parent
                  text: "󰅖"; textFormat: Text.PlainText
                  color: root.dim; font.family: Style.font.family; font.pixelSize: 13
                }
                MouseArea {
                  id: closeSettingsArea
                  anchors.fill: parent
                  onClicked: root.closeSettingsMenu()
                }
              }
            }
            Column {
              anchors {
                left: settingsGlyphText.right; leftMargin: 10
                right: settingsHeaderActions.left; rightMargin: 12
                verticalCenter: parent.verticalCenter
              }
              spacing: 2
              Text {
                width: parent.width
                text: root.settingsTitle; textFormat: Text.PlainText
                elide: Text.ElideRight
                color: root.fg; font.family: Style.font.family; font.pixelSize: 13; font.bold: true
              }
              Text {
                width: parent.width
                text: root.settingsStatus
                textFormat: Text.PlainText; elide: Text.ElideRight
                color: root.dim; font.family: Style.font.family; font.pixelSize: 10
              }
            }
          }

          // ---- Battery section: level, three readings, a quiet 24-hour chart
          //      and the power profiles. One number per idea, generous gaps.
          Rectangle {
            visible: root.settingsFocus === "battery"
            x: 18; y: 56; width: parent.width - 36; height: 6; radius: 3
            color: root.chip
            Rectangle {
              width: parent.width * root.batteryFraction; height: parent.height; radius: 3
              color: root.batteryFraction <= 0.15 ? root.urgent : root.accent
              Behavior on width { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
            }
          }

          Row {
            visible: root.settingsFocus === "battery"
            x: 18; y: 74; width: parent.width - 36; height: 26
            spacing: 12
            Repeater {
              model: [
                { label: strings.t("battery.size"), value: root.batteryReading("size") || "—" },
                { label: strings.t("battery.health"), value: root.batteryReading("health") || "—" },
                { label: UPower.onBattery ? strings.t("battery.timeLeft") : strings.t("battery.timeToFull"), value: root.batteryReading("time") || "—" }
              ]
              delegate: Column {
                required property var modelData
                width: (parent.width - 24) / 3
                spacing: 3
                Text {
                  width: parent.width; text: modelData.label; textFormat: Text.PlainText
                  color: root.dim; font.family: Style.font.family; font.pixelSize: 9
                  elide: Text.ElideRight
                }
                Text {
                  width: parent.width; text: modelData.value; textFormat: Text.PlainText
                  color: root.fg; font.family: Style.font.family; font.pixelSize: 12
                  elide: Text.ElideRight
                }
              }
            }
          }

          Item {
            visible: root.settingsFocus === "battery"
            x: 18; y: 108; width: parent.width - 36; height: 12
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("battery.history").toUpperCase(); textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 8
            }
            Text {
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              text: strings.t("battery.usage24h")
                .arg(Commons.I18n.formatNumber(Math.floor(root.batteryHistory.screen / 3600)))
                .arg(Commons.I18n.formatNumber(Math.floor((root.batteryHistory.screen % 3600) / 60)))
                .arg(Commons.I18n.formatNumber(Math.round(root.batteryHistory.used)))
              textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 9
            }
          }

          Item {
            visible: root.settingsFocus === "battery"
            x: 18; y: 124; width: parent.width - 36; height: 50
            Rectangle {
              anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
              height: 1
              color: root.dim; opacity: 0.18
            }
            Row {
              id: batteryChartRow
              anchors.fill: parent
              spacing: 2
              Repeater {
                model: root.batteryHistory.columns
                delegate: Item {
                  required property var modelData
                  width: (batteryChartRow.width - 46) / 24
                  height: batteryChartRow.height
                  Rectangle {
                    visible: modelData.level >= 0
                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                    height: modelData.level >= 0 ? Math.max(2, parent.height * modelData.level / 100) : 0
                    radius: 1
                    color: root.fg; opacity: 0.85
                  }
                }
              }
            }
          }

          Text {
            visible: root.settingsFocus === "battery"
            x: 18; y: 184
            text: strings.t("battery.powerProfile").toUpperCase(); textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 8
          }
          Row {
            visible: root.settingsFocus === "battery"
            x: 18; y: 196; width: parent.width - 36; height: 20
            spacing: 6
            Repeater {
              model: root.powerProfiles
              delegate: Rectangle {
                required property string modelData
                width: (parent.width - 12) / Math.max(1, root.powerProfiles.length)
                height: 20
                radius: 3
                color: root.activePowerProfile === modelData ? root.chip : "transparent"
                border.width: 1
                border.color: root.activePowerProfile === modelData ? root.dim : Qt.rgba(root.dim.r, root.dim.g, root.dim.b, 0.55)
                Text {
                  anchors.centerIn: parent
                  text: modelData === "power-saver" ? strings.t("battery.profilePowerSaver")
                    : (modelData === "balanced" ? strings.t("battery.profileBalanced")
                    : (modelData === "performance" ? strings.t("battery.profilePerformance")
                    : modelData.charAt(0).toUpperCase() + modelData.slice(1)))
                  textFormat: Text.PlainText
                  color: root.fg; font.family: Style.font.family; font.pixelSize: 9
                }
                MouseArea {
                  anchors.fill: parent
                  onClicked: root.setPowerProfile(modelData)
                }
              }
            }
          }

          // ---- Wi-Fi section: nearby and saved networks, connected first.
          //      The list scrolls inside the card, so saved profiles are not
          //      silently dropped when there are more than a few.
          Column {
            visible: root.settingsFocus === "wifi" && !root.wifiPromptOpen
            x: 18; y: 54; width: parent.width - 36
            spacing: 2
            Item {
              width: parent.width; height: 16
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("wifi.networks"); textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 9
              }
              Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: root.wifiNetworkRows.length > 0
                  ? strings.t("wifi.available").arg(root.wifiNetworkRows.length) : ""
                textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 9
              }
            }
            Flickable {
              id: wifiList
              width: parent.width
              height: Math.min(wifiColumn.implicitHeight, root.maxCardH - 54 - 16 - 8)
              contentWidth: width
              contentHeight: wifiColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              Column {
                id: wifiColumn
                width: wifiList.width
                spacing: 2
                Repeater {
                  model: root.wifiNetworkRows
                  delegate: Rectangle {
                    id: wifiRow
                    required property var modelData
                    width: parent.width; height: 25; radius: 6
                    color: wifiRowMouse.containsMouse ? root.chip
                      : (modelData.connected ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06) : "transparent")
                    Text {
                      x: 6; width: 18
                      anchors.verticalCenter: parent.verticalCenter
                      text: root.wifiSignalGlyph(modelData.signal); textFormat: Text.PlainText
                      color: modelData.connected ? root.fg : root.dim
                      font.family: Style.font.family; font.pixelSize: 13
                    }
                    Text {
                      x: 30; width: parent.width - 128
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.ssid; textFormat: Text.PlainText
                      elide: Text.ElideRight
                      color: modelData.connected ? root.fg : root.dim
                      font.family: Style.font.family; font.pixelSize: 11
                    }
                    Text {
                      anchors { right: parent.right; rightMargin: 28; verticalCenter: parent.verticalCenter }
                      text: modelData.connected ? strings.t("wifi.connected")
                        : (modelData.known ? strings.t("wifi.saved")
                        : (modelData.secured ? "󰌾" : ""))
                      textFormat: Text.PlainText
                      color: root.dim; font.family: Style.font.family; font.pixelSize: 9
                    }
                    MouseArea {
                      id: wifiRowMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      acceptedButtons: Qt.LeftButton | Qt.RightButton
                      onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                          var p = wifiRow.mapToItem(settingsMenuRoot, 0, 0)
                          root.openSettingsContext("wifi", modelData, p.x, p.y)
                        } else {
                          root.pressWifiRow(modelData)
                        }
                      }
                    }
                    // A visible handle for the same menu, so the extra actions
                    // are discoverable without knowing to right-click.
                    Rectangle {
                      id: wifiMore
                      width: 20; height: 20; radius: 10
                      anchors { right: parent.right; rightMargin: 2; verticalCenter: parent.verticalCenter }
                      color: wifiMoreMouse.containsMouse ? root.chip : "transparent"
                      Text {
                        anchors.centerIn: parent
                        text: "⋯"; textFormat: Text.PlainText
                        color: wifiMoreMouse.containsMouse ? root.fg : root.dim
                        font.family: Style.font.family; font.pixelSize: 12
                      }
                      MouseArea {
                        id: wifiMoreMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                          var p = wifiRow.mapToItem(settingsMenuRoot, 0, 0)
                          root.openSettingsContext("wifi", modelData, p.x, p.y)
                        }
                      }
                    }
                  }
                }
              }
            }
            Text {
              width: parent.width
              visible: root.wifiNetworkRows.length === 0
              text: !root.wifiTogglable ? strings.t("wifi.unavailable")
                : !Networking.wifiEnabled ? strings.t("wifi.turnOnToScan")
                : strings.t("wifi.none")
              textFormat: Text.PlainText; wrapMode: Text.WordWrap
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }
          }

          // ---- Passphrase form for a new secured network. It takes the
          //      list's place inside the same card, so the island keeps its
          //      shape instead of growing a second box over it.
          Column {
            visible: root.settingsFocus === "wifi" && root.wifiPromptOpen
            x: 18; y: 54; width: parent.width - 36
            spacing: 7

            Text {
              width: parent.width
              text: strings.t("wifi.connectTitle").arg(root.wifiPromptSsid)
              textFormat: Text.PlainText
              elide: Text.ElideRight
              color: root.fg; font.family: Style.font.family
              font.pixelSize: 12; font.weight: Font.DemiBold
            }

            Text {
              visible: root.wifiPromptEnterprise
              text: strings.t("wifi.username"); textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 9
            }
            Rectangle {
              visible: root.wifiPromptEnterprise
              width: parent.width; height: 28; radius: 7; color: root.chip
              TextInput {
                id: wifiIdentityInput
                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                verticalAlignment: TextInput.AlignVCenter
                color: root.fg; font.family: Style.font.family; font.pixelSize: 11
                selectByMouse: true; clip: true
                enabled: !root.wifiPromptBusy
                text: root.wifiPromptIdentity
                onTextChanged: root.wifiPromptIdentity = text
                onAccepted: if (wifiPasswordInput) wifiPasswordInput.forceActiveFocus()
                Keys.onEscapePressed: root.closeWifiPrompt()
              }
            }

            Text {
              text: strings.t("wifi.password"); textFormat: Text.PlainText
              color: root.dim; font.family: Style.font.family; font.pixelSize: 9
            }
            Rectangle {
              width: parent.width; height: 28; radius: 7; color: root.chip
              TextInput {
                id: wifiPasswordInput
                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                verticalAlignment: TextInput.AlignVCenter
                color: root.fg; font.family: Style.font.family; font.pixelSize: 11
                selectByMouse: true; clip: true
                enabled: !root.wifiPromptBusy
                echoMode: TextInput.Password
                text: root.wifiPromptPassword
                onTextChanged: root.wifiPromptPassword = text
                onAccepted: root.submitWifiPrompt()
                Keys.onEscapePressed: root.closeWifiPrompt()
              }
            }

            Text {
              width: parent.width
              visible: root.wifiPromptError !== ""
              text: root.wifiPromptError
              textFormat: Text.PlainText; wrapMode: Text.WordWrap
              color: root.urgent; font.family: Style.font.family; font.pixelSize: 9
            }

            Item {
              width: parent.width; height: 28
              Row {
                anchors.right: parent.right
                spacing: 8

                Rectangle {
                  width: 84; height: 28; radius: 7
                  color: wifiCancelMouse.containsMouse ? root.chip : "transparent"
                  border.width: 1
                  border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.16)
                  Text {
                    anchors.centerIn: parent
                    text: strings.t("wifi.cancel"); textFormat: Text.PlainText
                    color: root.dim; font.family: Style.font.family; font.pixelSize: 11
                  }
                  MouseArea {
                    id: wifiCancelMouse
                    anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.closeWifiPrompt()
                  }
                }

                Rectangle {
                  width: 92; height: 28; radius: 7
                  color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b,
                    root.wifiPromptBusy ? 0.35 : (wifiConnectMouse.containsMouse ? 0.9 : 0.75))
                  Text {
                    anchors.centerIn: parent
                    text: root.wifiPromptBusy ? strings.t("wifi.connecting")
                      : strings.t("wifi.connect")
                    textFormat: Text.PlainText
                    color: Qt.rgba(0, 0, 0, 0.9)
                    font.family: Style.font.family; font.pixelSize: 11; font.weight: Font.DemiBold
                  }
                  MouseArea {
                    id: wifiConnectMouse
                    anchors.fill: parent; hoverEnabled: true
                    enabled: !root.wifiPromptBusy
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.submitWifiPrompt()
                  }
                }
              }
            }
          }

          // ---- Bluetooth section: connected, paired and discovered devices.
          //      Scrolling keeps every paired device reachable; right-click or
          //      the trailing dots open connect/forget/trust actions.
          Column {
            visible: root.settingsFocus === "bluetooth"
            x: 18; y: 54; width: parent.width - 36
            spacing: 2
            Item {
              width: parent.width; height: 16
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.btAdapter && root.btAdapter.discovering
                  ? strings.t("bluetooth.scanning") : strings.t("bluetooth.paired")
                textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 9
              }
              Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: root.bluetoothRows.length > 0
                  ? strings.t("bluetooth.available").arg(root.bluetoothRows.length) : ""
                textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 9
              }
            }
            Flickable {
              id: btList
              width: parent.width
              height: Math.min(btColumn.implicitHeight, root.maxCardH - 54 - 16 - 8)
              contentWidth: width
              contentHeight: btColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              Column {
                id: btColumn
                width: btList.width
                spacing: 2
                Repeater {
                  model: root.bluetoothRows
                  delegate: Rectangle {
                    id: btRow
                    required property var modelData
                    width: parent.width; height: 25; radius: 6
                    color: btRowMouse.containsMouse ? root.chip
                      : (modelData.connected ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06) : "transparent")
                    Text {
                      x: 6; width: 18
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.connected ? "󰂱" : "󰂯"; textFormat: Text.PlainText
                      color: modelData.connected ? root.fg : root.dim
                      font.family: Style.font.family; font.pixelSize: 13
                    }
                    Text {
                      x: 30; width: parent.width - 128
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.name; textFormat: Text.PlainText
                      elide: Text.ElideRight
                      color: modelData.connected ? root.fg : root.dim
                      font.family: Style.font.family; font.pixelSize: 11
                    }
                    Text {
                      anchors { right: parent.right; rightMargin: 28; verticalCenter: parent.verticalCenter }
                      text: modelData.connected
                        ? (modelData.battery >= 0
                          ? Commons.I18n.formatNumber(Math.round(modelData.battery * 100)) + "%"
                          : strings.t("bluetooth.connected"))
                        : (modelData.known ? strings.t("bluetooth.saved") : strings.t("bluetooth.availableOne"))
                      textFormat: Text.PlainText
                      color: root.dim; font.family: Style.font.family; font.pixelSize: 9
                    }
                    MouseArea {
                      id: btRowMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      acceptedButtons: Qt.LeftButton | Qt.RightButton
                      onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                          var p = btRow.mapToItem(settingsMenuRoot, 0, 0)
                          root.openSettingsContext("bluetooth", modelData, p.x, p.y)
                        } else {
                          root.pressBluetoothRow(modelData)
                        }
                      }
                    }
                    Rectangle {
                      id: btMore
                      width: 20; height: 20; radius: 10
                      anchors { right: parent.right; rightMargin: 2; verticalCenter: parent.verticalCenter }
                      color: btMoreMouse.containsMouse ? root.chip : "transparent"
                      Text {
                        anchors.centerIn: parent
                        text: "⋯"; textFormat: Text.PlainText
                        color: btMoreMouse.containsMouse ? root.fg : root.dim
                        font.family: Style.font.family; font.pixelSize: 12
                      }
                      MouseArea {
                        id: btMoreMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                          var p = btRow.mapToItem(settingsMenuRoot, 0, 0)
                          root.openSettingsContext("bluetooth", modelData, p.x, p.y)
                        }
                      }
                    }
                  }
                }
              }
            }
            Text {
              width: parent.width
              visible: root.bluetoothRows.length === 0
              text: !root.btAdapter ? strings.t("bluetooth.noAdapter")
                : !root.btAdapter.enabled ? strings.t("bluetooth.turnOnToScan")
                : strings.t("bluetooth.none")
              textFormat: Text.PlainText; wrapMode: Text.WordWrap
              color: root.dim; font.family: Style.font.family; font.pixelSize: 10
            }
          }

          // ---- Row action menu: right-click or the trailing dots on a
          //      Wi-Fi/Bluetooth row. It floats over the list, so the card
          //      keeps its height and does not jump under the pointer.
          Item {
            id: settingsContextLayer
            visible: root.settingsContextOpen
            z: 30
            x: 0; y: 46; width: parent.width; height: parent.height - 46

            // Click anywhere outside the action card to dismiss it. The header
            // stays above this layer, so its close button still works.
            MouseArea {
              anchors.fill: parent
              onClicked: root.closeSettingsContext()
            }

            Rectangle {
              id: settingsContextCard
              readonly property real menuW: 196
              readonly property real menuH: settingsContextColumn.implicitHeight + 8
              x: Math.max(8, Math.min(root.settingsContextX + 24, parent.width - menuW - 8))
              y: Math.max(4, Math.min(root.settingsContextY - 46 + 27, parent.height - menuH - 8))
              width: menuW
              height: menuH
              radius: 10
              color: Qt.rgba(0, 0, 0, 0.94)
              border.width: 1
              border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.18)

              Column {
                id: settingsContextColumn
                x: 4; y: 4; width: parent.width - 8
                spacing: 0
                Repeater {
                  model: root.settingsContextActions
                  delegate: Rectangle {
                    required property var modelData
                    width: parent.width; height: 28; radius: 6
                    color: settingsContextRowMouse.containsMouse ? root.chip : "transparent"
                    Text {
                      anchors {
                        left: parent.left; leftMargin: 10
                        right: parent.right; rightMargin: 10
                        verticalCenter: parent.verticalCenter
                      }
                      text: modelData.label; textFormat: Text.PlainText
                      elide: Text.ElideRight
                      color: modelData.danger ? root.urgent : root.fg
                      font.family: Style.font.family; font.pixelSize: 11
                    }
                    MouseArea {
                      id: settingsContextRowMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.settingsContextAction(modelData.id)
                    }
                  }
                }
              }
            }
          }
        }

        // ================= Tray app menu =================
        // One app's own D-Bus menu, drawn inside the island: the shell does not
        // run in QApplication mode, so Quickshell cannot show a platform menu.
        // Opening a submenu pushes a new QsMenuOpener (see enterTraySubmenu).
        Item {
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: root.trayMenuOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

          // Header: back chevron for a submenu, the app or submenu name, and
          // the close button pinned to the right edge.
          Item {
            x: 18; y: 12; width: parent.width - 36; height: 32

            Row {
              id: trayHeaderRow
              anchors { left: parent.left; right: trayClose.left; rightMargin: 10; verticalCenter: parent.verticalCenter }
              spacing: 8

              Rectangle {
                id: trayBack
                visible: root.trayMenuDepth > 0
                width: 24; height: 24; radius: 12
                color: trayBackMouse.containsMouse ? root.chip : "transparent"
                Text {
                  anchors.centerIn: parent
                  text: "󰅁"; textFormat: Text.PlainText
                  color: root.fg; font.family: Style.font.family; font.pixelSize: 13
                }
                MouseArea {
                  id: trayBackMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  onClicked: root.leaveTraySubmenu()
                }
              }

              Text {
                width: trayHeaderRow.width - (root.trayMenuDepth > 0 ? 32 : 0)
                text: root.trayMenuTitle; textFormat: Text.PlainText
                elide: Text.ElideRight
                color: root.fg; font.family: Style.font.family; font.pixelSize: 13; font.bold: true
              }
            }

            Rectangle {
              id: trayClose
              width: 24; height: 24; radius: 12
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              color: trayCloseMouse.pressed ? root.chip : "transparent"
              Text {
                anchors.centerIn: parent
                text: "󰅖"; textFormat: Text.PlainText
                color: root.dim; font.family: Style.font.family; font.pixelSize: 13
              }
              MouseArea {
                id: trayCloseMouse
                anchors.fill: parent
                onClicked: root.closeTrayMenu()
              }
            }
          }

          Flickable {
            id: trayMenuList
            x: 14; y: 50; width: parent.width - 28
            height: Math.max(0, parent.height - 62)
            contentWidth: width
            contentHeight: trayMenuColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            interactive: contentHeight > height

            Column {
              id: trayMenuColumn
              width: trayMenuList.width
              spacing: 0

              Repeater {
                model: root.trayMenuRows()
                delegate: Item {
                  required property var modelData
                  width: trayMenuColumn.width
                  height: modelData.isSeparator ? 9 : 28
                  opacity: modelData.enabled ? 1 : 0.45

                  Rectangle {
                    visible: modelData.isSeparator
                    anchors {
                      left: parent.left; right: parent.right
                      leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter
                    }
                    height: 1
                    color: root.dim; opacity: 0.25
                  }

                  Rectangle {
                    visible: !modelData.isSeparator
                    anchors.fill: parent
                    radius: 6
                    color: trayEntryMouse.containsMouse && modelData.enabled ? root.chip : "transparent"
                  }

                  // Check/radio tick, only for entries that use one.
                  Text {
                    visible: !modelData.isSeparator && modelData.buttonType !== QsMenuButtonType.None
                    width: 18
                    anchors { left: parent.left; leftMargin: 4; verticalCenter: parent.verticalCenter }
                    horizontalAlignment: Text.AlignHCenter
                    text: modelData.checkState === Qt.Checked ? "󰄬" : ""
                    textFormat: Text.PlainText
                    color: root.fg; font.family: Style.font.family; font.pixelSize: 11
                  }

                  Image {
                    id: trayEntryIcon
                    visible: !modelData.isSeparator && String(modelData.icon || "") !== ""
                    anchors { left: parent.left; leftMargin: 24; verticalCenter: parent.verticalCenter }
                    width: 15; height: 15
                    fillMode: Image.PreserveAspectFit
                    sourceSize.width: 30
                    sourceSize.height: 30
                    source: String(modelData.icon || "")
                  }

                  Text {
                    visible: !modelData.isSeparator
                    anchors {
                      left: parent.left
                      leftMargin: trayEntryIcon.visible ? 46
                        : (modelData.buttonType !== QsMenuButtonType.None ? 26 : 12)
                      right: traySubmenuGlyph.left; rightMargin: 8
                      verticalCenter: parent.verticalCenter
                    }
                    text: modelData.text; textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: root.fg; font.family: Style.font.family; font.pixelSize: 11
                  }

                  Text {
                    id: traySubmenuGlyph
                    visible: !modelData.isSeparator && modelData.hasChildren
                    anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "󰅂"; textFormat: Text.PlainText
                    color: root.dim; font.family: Style.font.family; font.pixelSize: 11
                  }

                  MouseArea {
                    id: trayEntryMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !modelData.isSeparator && modelData.enabled
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.triggerTrayEntry(modelData)
                  }
                }
              }
            }
          }
        }


        // ================= Hover card, page 3: lyrics =================

        Item {
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: view.card3 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }

          Text {
            x: 18; y: 12; width: parent.width - 36
            text: root.hasMedia ? (root.player.trackArtist !== "" ? root.player.trackArtist + " — " + root.player.trackTitle : root.player.trackTitle) : ""
            textFormat: Text.PlainText; elide: Text.ElideRight
            color: root.dim; font.family: Style.font.family; font.pixelSize: 11
          }

          // The whole stack of synced lines; the column slides so the line
          // being sung sits in the middle. Click a line to seek to it.
          Item {
            id: lyricCard
            x: 18; y: 30; width: parent.width - 36; height: parent.height - 56
            clip: true
            visible: root.hasSyncedLines
            readonly property real lineH: 17
            Column {
              width: parent.width
              spacing: 4
              y: lyricCard.height / 2 - lyricCard.lineH / 2 - root.lyricIndex * (lyricCard.lineH + 4)
              Behavior on y { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
              Repeater {
                model: root.hasSyncedLines ? root.lyrics.lines : []
                delegate: Text {
                  required property int index
                  required property var modelData
                  readonly property int dist: Math.abs(index - root.lyricIndex)
                  width: parent ? parent.width : 0
                  height: lyricCard.lineH
                  verticalAlignment: Text.AlignVCenter
                  text: modelData.text; textFormat: Text.PlainText
                  elide: Text.ElideRight
                  color: dist === 0 ? root.fg : root.dim
                  opacity: dist === 0 ? 1 : Math.max(0.3, 0.85 - dist * 0.2)
                  font.family: Style.font.family; font.pixelSize: dist === 0 ? 14 : 12; font.bold: dist === 0
                  MouseArea {
                    anchors.fill: parent
                    onClicked: {
                      var p = root.player
                      if (p && p.canSeek && p.positionSupported) p.position = Math.max(0, modelData.time)
                    }
                  }
                }
              }
            }
          }

          // Plain lyrics when the track has no timestamps, then the
          // placeholders for instrumental tracks, misses and idle.
          Text {
            x: 18; y: 30; width: parent.width - 36; height: parent.height - 56
            visible: !root.hasSyncedLines && root.hasPlainLines
            text: root.lyrics ? root.lyrics.plain : ""
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: root.fg; font.family: Style.font.family; font.pixelSize: 12
          }
          Text {
            anchors.centerIn: parent
            visible: !root.hasSyncedLines && !root.hasPlainLines
            text: !root.hasMedia ? "Nothing playing"
              : (root.lyrics && root.lyrics.instrumental ? "Instrumental"
              : (root.lyrics ? "No lyrics found" : "Looking up lyrics…"))
            textFormat: Text.PlainText
            color: root.dim; font.family: Style.font.family; font.pixelSize: 13
          }
        }

        // Page dots, shared by both cards; click to switch.
        Row {
          anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 7 }
          spacing: 6
          opacity: root.takeover === "" && root.expanded && !root.settingsMenuOpen && !root.trayMenuOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
          Repeater {
            model: root.pageCount
            delegate: Rectangle {
              required property int index
              width: root.page === index ? 14 : 5; height: 5; radius: 2.5
              color: root.page === index ? root.fg : root.dim
              Behavior on width { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
              MouseArea {
                anchors.fill: parent; anchors.margins: -6
                hoverEnabled: true
                onEntered: root.showTip(["Now playing", "Controls", "System info", "Lyrics"][index] || "", parent)
                onExited: root.hideTip(parent)
                onClicked: root.page = index
              }
            }
          }
        }

        // Shortcuts are part of the Island surface, not the bar. They sit in
        // the top-right corner of the card so the controls stay one click away
        // even though the idle pill itself shows only the time.
        Row {
          id: settingsShortcutButtons
          x: parent.width - width - 16
          y: 14
          width: 110; height: 24
          spacing: 4
          z: 10
          visible: root.takeover === "" && root.expanded && !root.settingsMenuOpen && !root.trayMenuOpen && root.page === 0

          Rectangle {
            width: 54; height: 24; radius: 12; color: root.chip
            Row {
              anchors.centerIn: parent
              spacing: 3
              Text {
                text: root.batteryPresent ? root.batteryGlyph : "󰂑"; textFormat: Text.PlainText
                color: root.batteryFraction <= 0.15 ? root.urgent : root.fg
                font.family: Style.font.family; font.pixelSize: 14
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                visible: root.batteryPresent
                text: Commons.I18n.formatNumber(Math.round(root.batteryFraction * 100)) + "%"
                textFormat: Text.PlainText
                color: root.fg; font.family: Style.font.family; font.pixelSize: 10
                anchors.verticalCenter: parent.verticalCenter
              }
            }
            MouseArea {
              anchors.fill: parent; hoverEnabled: true
              onEntered: root.showTip(strings.t("battery.title") + " settings", parent)
              onExited: root.hideTip(parent)
              onClicked: root.toggleSettingsMenu("battery")
            }
          }
          Rectangle {
            width: 24; height: 24; radius: 12; color: root.chip
            Text {
              anchors.centerIn: parent
              text: root.connectedWifi ? "󰤨" : (Networking.wifiEnabled ? "󰤭" : "󰤮")
              textFormat: Text.PlainText
              color: root.connectedWifi ? root.fg : root.dim
              font.family: Style.font.family; font.pixelSize: 14
            }
            MouseArea {
              anchors.fill: parent; hoverEnabled: true
              onEntered: root.showTip("Wi-Fi settings", parent)
              onExited: root.hideTip(parent)
              onClicked: root.toggleSettingsMenu("wifi")
            }
          }
          Rectangle {
            width: 24; height: 24; radius: 12; color: root.chip
            Text {
              anchors.centerIn: parent
              text: root.btConnectedName !== "" ? "󰂱" : (root.btAdapter && root.btAdapter.enabled ? "󰂯" : "󰂲")
              textFormat: Text.PlainText
              color: root.btAdapter && root.btAdapter.enabled ? root.fg : root.dim
              font.family: Style.font.family; font.pixelSize: 14
            }
            MouseArea {
              anchors.fill: parent; hoverEnabled: true
              onEntered: root.showTip("Bluetooth settings", parent)
              onExited: root.hideTip(parent)
              onClicked: root.toggleSettingsMenu("bluetooth")
            }
          }
        }
      }
    }

    // Tooltip bubble: visual only, outside the input mask.
    Rectangle {
      id: tip
      opacity: root.tipText !== "" && root.expanded && root.takeover === "" ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
      width: tipLabel.implicitWidth + 20
      height: tipLabel.implicitHeight + 10
      radius: height / 2
      color: root.bodyColor
      border.width: 1
      border.color: root.chip
      x: Math.max(4, Math.min(win.width - width - 4, root.tipCx - width / 2))
      y: pill.y + pill.height + 6
      Text {
        id: tipLabel
        anchors.centerIn: parent
        text: root.tipText; textFormat: Text.PlainText
        color: root.fg; font.family: Style.font.family; font.pixelSize: 11
      }
    }
  }
}
