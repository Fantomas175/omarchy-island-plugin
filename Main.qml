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
import "LauncherModel.js" as LauncherModel
import "IslandMenus.js" as IslandMenus
import "Lyrics.js" as Lyrics
import "Settings.js" as Settings
import "SystemModel.js" as SystemModel
import "TerminalRender.js" as TerminalRender
import "/usr/share/omarchy/shell/plugins/menu/MenuModel.js" as OmarchyMenuModel

// OmaIsland: a Dynamic Island style pill. It idles as a clock, opens into
// now-playing, controls, system and lyrics cards, and takes over briefly for
// notifications, volume, brightness, workspaces, caps lock and power changes.
Item {
  id: root
  property var shell: null
  property var manifest: null
  property var settings: ({})

  readonly property string pluginId: manifest && manifest.id ? manifest.id : "io.github.kushalmeghani1644.island"

  // Remote lookups run through fetch.sh, which stops curl at the byte budget
  // and prints nothing for oversized responses, so the shell never buffers an
  // unbounded response; each caller chooses when it runs.
  readonly property string fetchScript: Qt.resolvedUrl("fetch.sh").toString().replace("file://", "")
  readonly property string searchScript: Qt.resolvedUrl("search.sh").toString().replace("file://", "")
  readonly property string barWidgetScript: Qt.resolvedUrl("bar-widgets.sh").toString().replace("file://", "")
  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property int lyricsMaxBytes: 524288
  // wttr's j1 report carries current conditions and the next days in one
  // bounded response (usually well under 64 KiB).
  readonly property int weatherMaxBytes: 65536

  // Disabling a plugin makes the shell drop its shell.json entry, so it comes
  // back on re-enable with only an id: lyrics, weather, clocks and opacity are
  // all gone. Cache the last values seen and put them back when they return.
  readonly property string stateDir: {
    var home = Quickshell.env("XDG_STATE_HOME")
    if (!home) home = Quickshell.env("HOME") + "/.local/state"
    return home
  }
  readonly property string settingsCachePath: stateDir + "/omarchy/oma-island-settings.json"
  property var savedSettings: ({})
  property bool savedSettingsReady: false
  property var configEntry: null
  property bool configReady: false
  property int restoreAttempts: 0
  onShellChanged: if (shell) root.reconcileSettings()

  // Service plugins are handed no settings, so read this plugin's entry (and
  // the bar layout) from shell.json and follow edits to it.
  FileView {
    id: configFile
    path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omarchy/shell.json"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      try {
        var cfg = JSON.parse(text())
        var list = cfg && Array.isArray(cfg.plugins) ? cfg.plugins : []
        var entry = null
        for (var i = 0; i < list.length; i++)
          if (list[i] && list[i].id === root.pluginId) { entry = list[i]; break }
        root.configEntry = entry
        root.configReady = true
        root.reconcileSettings()
        var ids = ({})
        var zones = []
        root.weatherUnit = ""
        var layout = cfg && cfg.bar && cfg.bar.layout ? cfg.bar.layout : null
        if (layout) for (var section in layout) {
          var entries = layout[section]
          if (!Array.isArray(entries)) continue
          for (var j = 0; j < entries.length; j++) {
            var barEntry = entries[j]
            var eid = barEntry && typeof barEntry === "object" ? barEntry.id : barEntry
            if (typeof eid === "string" && eid !== "") ids[eid] = true
            if (eid === "omarchy.weather" && barEntry && typeof barEntry === "object")
              root.weatherUnit = String(barEntry.unit || "")
            // Elsewhen is the bar's world clock. When the island has no clocks
            // of its own, its menu shows the cities already on the bar.
            if (eid === "omarchy.elsewhen" && barEntry && Array.isArray(barEntry.cities))
              for (var k = 0; k < barEntry.cities.length && zones.length < 6; k++) {
                var city = barEntry.cities[k]
                if (!city || typeof city.zone !== "string" || city.zone === "") continue
                if (!/^[A-Za-z0-9_+\-\/]+$/.test(city.zone)) continue
                zones.push({ label: String(city.name || city.zone.split("/").pop()), tz: city.zone })
              }
          }
        }
        root.barWidgetIds = ids
        root.barClockZones = zones
        root.refreshBarWidgets()
      } catch (e) { /* keep the last good settings while the file is mid-write */ }
    }
  }
  FileView {
    id: settingsCache
    path: root.settingsCachePath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var parsed = null
      if (text().trim()) {
        try { parsed = JSON.parse(text()) } catch (e) { parsed = null }
      }
      root.savedSettings = Settings.isRecord(parsed) ? parsed : ({})
      root.savedSettingsReady = true
      root.reconcileSettings()
    }
    onLoadFailed: function(error) {
      root.savedSettings = ({})
      root.savedSettingsReady = true
      root.reconcileSettings()
    }
    onSaveFailed: function(error) {
      console.warn("OmaIsland: cannot save its settings cache:", FileViewError.toString(error))
    }
  }
  // Merge the cache with shell.json, then write back whatever the entry lost.
  // Waits for both files so the first read of either cannot look like a reset.
  function reconcileSettings() {
    if (!root.configReady || !root.savedSettingsReady) return
    var result = Settings.fill(root.configEntry, root.savedSettings)
    if (!Settings.equal(result.cache, root.savedSettings)) {
      root.savedSettings = result.cache
      root.saveSettingsCache()
    }
    root.settings = result.settings
    if (!result.missing) return
    root.restoreSettings(result.settings)
  }
  function saveSettingsCache() {
    var next = JSON.stringify(root.savedSettings)
    if (next === settingsCache.text()) return
    settingsCache.setText(next)
  }
  function restoreSettings(effective) {
    if (!root.shell || typeof root.shell.updateEntryInline !== "function") return
    var entry = { id: root.pluginId }
    for (var key in effective) entry[key] = effective[key]
    var restored = false
    try { restored = root.shell.updateEntryInline(root.pluginId, entry) === true }
    catch (e) { restored = false }
    // The enable write may still be in flight while the plugin loads; retry
    // briefly rather than leaving shell.json with a bare id entry.
    if (!restored && root.restoreAttempts < 4) {
      root.restoreAttempts++
      restoreRetry.restart()
    } else {
      root.restoreAttempts = 0
    }
  }
  Timer {
    id: restoreRetry
    interval: 500
    repeat: false
    onTriggered: root.reconcileSettings()
  }
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Theme. The pill stays black, so theme text colours are lifted to a
  // minimum lightness to stay readable on it.
  function lift(c, minL) { return Qt.hsla(c.hslHue, c.hslSaturation, Math.max(c.hslLightness, minL), 1) }
  readonly property color fg: lift(Commons.Color.foreground, 0.88)
  readonly property color dim: lift(Commons.Color.muted, 0.7)
  readonly property color accent: lift(Commons.Color.accent, 0.62)
  readonly property color urgent: Commons.Color.urgent
  readonly property color orange: "#ff9f0a"
  readonly property color green: "#30d158"
  property real dragOpacity: -1
  readonly property real bodyOpacity: dragOpacity >= 0 ? dragOpacity
    : (settings && settings.opacity !== undefined ? Math.max(0.3, Math.min(1, Number(settings.opacity))) : 0.7)
  function saveOpacity(v) {
    var entry = { id: pluginId }
    for (var k in settings) if (k !== "id") entry[k] = settings[k]
    entry.opacity = Math.round(v * 100) / 100
    settings = entry
    dragOpacity = -1
    if (shell && typeof shell.updateEntryInline === "function") shell.updateEntryInline(entry.id, entry)
  }
  readonly property color bodyColor: Qt.rgba(0, 0, 0, bodyOpacity)
  // The launcher is a working surface, so it keeps a readable backdrop even
  // when the pill itself is set fairly transparent.
  readonly property color surfaceColor: (launcherOpen || terminalOpen) ? Qt.rgba(0, 0, 0, Math.max(0.93, bodyOpacity)) : bodyColor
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
    len = player.lengthSupported ? (player.length || 0) : 0
  }
  Timer {
    interval: 1000
    repeat: true
    running: root.expanded && root.hasMedia && (root.page === 0 || root.page === root.lyricsPage)
    triggeredOnStart: true
    onTriggered: root.syncPosition()
  }

  // ---- Lyrics: on unless "lyrics": false. Each track is looked up once.
  readonly property bool lyricsEnabled: Settings.lyricsEnabled(settings)
  readonly property string lyricsUA: "OmaIsland/1.17.2 (+https://github.com/KushalMeghani1644/OmaIsland)"
  property var lyrics: null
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
    lyricsGetProc.command = [root.fetchScript, String(root.lyricsMaxBytes),
      "https://lrclib.net/api/get?artist_name=" + encodeURIComponent(artist)
        + "&track_name=" + encodeURIComponent(title)
        + (player.trackAlbum ? "&album_name=" + encodeURIComponent(String(player.trackAlbum)) : "")
        + (player.length ? "&duration=" + Math.round(player.length) : ""),
      "-A", root.lyricsUA, "-H", "Accept: application/json"]
    lyricsGetProc.running = true
  }
  Timer { id: lyricsDebounce; interval: 800; onTriggered: root.fetchLyrics() }
  function adoptLyrics(raw) {
    lyrics = Lyrics.build(Lyrics.isRecord(raw) ? raw : null, trackKey)
  }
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
    lyricsSearchProc.command = [root.fetchScript, String(root.lyricsMaxBytes),
      "https://lrclib.net/api/search?artist_name=" + encodeURIComponent(artist)
        + "&track_name=" + encodeURIComponent(title),
      "-A", root.lyricsUA, "-H", "Accept: application/json"]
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

  Process {
    id: terminalProc
    command: [root.terminalRunner]
    workingDirectory: root.homeDir
    stdinEnabled: true
    stdout: SplitParser { onRead: function(line) { root.handleTerminalMessage(line) } }
    stderr: SplitParser { onRead: function(line) {
      var message = String(line || "")
      if (message === "") return
      root.terminalError = message.slice(0, 500)
      console.warn("OmaIsland terminal renderer:", message)
    } }
    onStarted: {
      root.terminalProcReady = true
      root.terminalError = ""
      root.terminalSend({ type: "init", columns: root.terminalColumns, rows: root.terminalRows, palette: root.terminalPalette() })
      Qt.callLater(function() { root.terminalResize() })
      Qt.callLater(function() { root.terminalFlush() })
    }
    onExited: function(code, status) {
      root.terminalProcReady = false; root.terminalRunning = false; root.terminalBackgroundCount = 0
      root.terminalBackgroundAlive = false; root.terminalBackgroundRunning = false; root.terminalBackgroundCommands = []
      root.terminalCursor = null; root.terminalStatus = root.terminalOpen ? "renderer stopped" : "hidden"
      if (root.terminalOpen && code !== 0) root.terminalError = "Terminal renderer exited; reopen to retry."
    }
  }

  Process {
    id: clipboardProc
    command: ["wl-paste", "-n"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.terminalSend({ type: "paste", text: text }) }
  }

  Component.onDestruction: {
    if (terminalProc.running) terminalProc.running = false
    if (clipboardProc.running) clipboardProc.running = false
  }

  // ---- Takeover state. "" is idle; otherwise notif | volume | brightness |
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
  property bool forcedOpen: false
  property bool settingsMenuOpen: false
  property string settingsFocus: "battery"
  property string pendingSettingsFocus: "battery"
  property bool menuSwitching: false
  readonly property var menuSections: ["battery", "wifi", "bluetooth", "weather", "clocks", "agents"]
  property bool pendingLyricsPage: false
  property bool settingsContextOpen: false
  property string settingsContextKind: ""
  property var settingsContextRow: null
  property real settingsContextX: 0
  property real settingsContextY: 0
  property bool wifiPromptOpen: false
  property string wifiPromptSsid: ""
  property string wifiPromptPassword: ""
  property string wifiPromptIdentity: ""
  property bool wifiPromptEnterprise: false
  property bool wifiPromptBusy: false
  property string wifiPromptError: ""
  property int page: 0
  // Quick terminal: a pill-sized terminal surface rendered from compact,
  // dirty rich-text rows. A hidden session keeps running and reports itself.
  property bool terminalOpen: false
  property var terminalRowsHtml: []
  property var terminalRowsBackground: []
  property var terminalOverlay: null
  property bool terminalDimmed: false
  property int terminalColumns: 80
  property int terminalRows: 24
  property var terminalCursor: null
  property string terminalStatus: "ready"
  property bool terminalRunning: false
  property int terminalBackgroundCount: 0
  property bool terminalConfirm: false
  property bool terminalApplicationCursor: false
  property bool terminalBackgroundAlive: false
  property bool terminalBackgroundRunning: false
  property var terminalBackgroundCommands: []
  Timer {
    id: terminalFocusPrimeTimer
    interval: 75
    onTriggered: if (root.terminalOpen) terminalFocus.forceActiveFocus()
  }
  onTerminalConfirmChanged: {
    if (terminalConfirm) { terminalFocus.scale = 0.97; terminalConfirmSpring.restart() }
    else terminalFocus.scale = 1.0
  }
  property bool terminalProcReady: false
  property var terminalPendingMessages: []
  property string terminalError: ""
  // Launcher: the pill becomes a search field for apps, files, folders and
  // the web. Opened by Super+Space through the `launcher` IPC command.
  property bool launcherOpen: false
  property string launcherQuery: ""
  property int launcherIndex: 0
  property bool launcherSearching: false
  property var launcherFileResults: []
  property var launcherCommands: []
  property bool launcherCommandsLoaded: false
  property var launcherMenuBaseItems: []
  property var launcherMenuExtensionItems: []
  property bool launcherMenuBaseLoaded: false
  property bool launcherMenuExtensionLoaded: false
  property bool launcherMenuLanguageLoaded: false
  property bool launcherMenuCatalogLoaded: false
  property string launcherMenuLanguage: "en"
  property var launcherMenuCatalog: ({})
  property bool launcherMenuLoaded: false
  property bool launcherMenuView: false
  property string launcherMenuMode: "menu"
  property string launcherMenuActive: "root"
  property var launcherMenuStack: []
  property var launcherMenuItemsById: ({})
  property var launcherMenuItemOrder: []
  property var launcherMenuWhen: ({})
  property var launcherMenuChecked: ({})
  property var launcherMenuDisabled: ({})
  property bool launcherMenuGuardsReady: false
  property bool launcherMenuGuardsPending: false
  property bool launcherMenuAltHeld: false
  property var launcherMenuProvidersLoaded: ({})
  property var launcherMenuProviderQueue: []
  property var launcherKeybindings: []
  property bool launcherKeybindingsLoaded: false
  property var launcherSearchProc: null
  property int launcherSearchSerial: 0
  readonly property real launcherWidth: root.launcherMenuView ? 520 : 640
  readonly property real launcherHeight: root.launcherMenuView ? 500 : 420
  readonly property real terminalWidth: 680
  readonly property real terminalHeight: 430
  readonly property real terminalHeaderHeight: 58
  readonly property real terminalFooterHeight: 24
  readonly property real terminalMargin: 12
  readonly property real terminalBodyWidth: terminalWidth - 2 * terminalMargin
  readonly property real terminalBodyHeight: terminalHeight - terminalHeaderHeight - terminalFooterHeight - terminalMargin
  readonly property int terminalFontSize: Style.font.body
  FontMetrics {
    id: terminalFontMetrics
    font.family: Style.font.family
    font.pixelSize: root.terminalFontSize
  }
  readonly property real terminalCellW: terminalFontMetrics.averageCharacterWidth > 0 ? terminalFontMetrics.averageCharacterWidth : 7.2
  readonly property real terminalCellH: terminalFontMetrics.height > 0 ? terminalFontMetrics.height : 15
  readonly property string terminalRunner: decodeURIComponent(Qt.resolvedUrl("quick-terminal/run.sh").toString().replace("file://", ""))
  readonly property bool expanded: !menuSwitching && (hovered || peek || forcedOpen || settingsMenuOpen || trayMenuOpen || wifiPromptOpen || launcherOpen || terminalOpen)
  Timer { id: forcedTimer; interval: 30000; onTriggered: root.forcedOpen = false }
  Timer {
    id: settingsMenuSwitchTimer
    interval: 350
    onTriggered: {
      root.settingsFocus = root.pendingSettingsFocus
      root.menuSwitching = false
      if (root.pendingLyricsPage) {
        root.pendingLyricsPage = false
        root.page = root.lyricsPage
        root.forcedOpen = true
      } else {
        root.settingsMenuOpen = true
      }
    }
  }
  onForcedOpenChanged: if (forcedOpen) { forcedTimer.restart(); leaveTimer.stop() }

  function showTakeover(kind, icon, title, body, value, ms) {
    // Nothing takes the pill from under the cursor; the card already shows it.
    if (hovered || forcedOpen || settingsMenuOpen || trayMenuOpen || launcherOpen || terminalOpen) return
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
  Timer {
    id: leaveTimer
    interval: (root.settingsMenuOpen || root.trayMenuOpen) ? 700 : (root.expanded ? 500 : 250)
    onTriggered: {
      if (root.wifiPromptOpen && root.wifiPromptBusy) return
      root.hovered = false
      root.forcedOpen = false
      if (root.settingsMenuOpen) root.closeSettingsMenu()
      if (root.trayMenuOpen) root.closeTrayMenu()
    }
  }
  // Layer-shell hover can go stale; while expanded, ask Hyprland where the
  // pointer really is and start the leave grace when it has left the zone.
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
    interval: 500
    repeat: true
    running: root.hovered && root.autoHide
    onTriggered: if (!cursorPosProc.running) cursorPosProc.running = true
  }

  property string lastTrack: ""
  readonly property string trackKey: hasMedia ? (player.trackTitle + "|" + player.trackArtist) : ""
  onTrackKeyChanged: {
    if (trackKey !== "" && trackKey !== lastTrack && playing) peekPop(3000)
    lastTrack = trackKey
    syncPosition()
    if (lyricsEnabled && trackKey !== "") { lyrics = null; lyricsDebounce.restart() }
  }
  // ---- Notifications: eavesdrop on the session bus. A notification with
  //      actions keeps the shell's toast alive until the card closes.
  property int nStage: 0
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
        } else if (root.nActions.length < 20) root.nActions.push(m[1].slice(0, 128))
      }
    }
  }
  function finishNotification() {
    var s = nStrings
    if (s[0] === "omarchy-action" || (s[2] === "" && s[3] === "")) return
    if (stDnd) return
    if (hovered || forcedOpen || settingsMenuOpen || trayMenuOpen || launcherOpen || terminalOpen) return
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
  Process { id: killProc; command: ["omarchy-shell", "-q", "notifications", "dismissOne"] }
  Timer { id: toastKill; interval: 60; onTriggered: if (!killProc.running) killProc.running = true }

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

  // ---- Brightness: discover the backlight device instead of assuming one.
  property string backlightPath: ""
  property real brightMax: 1
  property real lastBright: -1
  property real brightVal: 0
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
  Timer { interval: 500; repeat: true; running: root.capsPath !== ""; onTriggered: capsFile.reload() }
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

  // ---- Privacy: mic activity comes straight from Pipewire capture streams,
  //      filtered the same way the bar's microphone widget filters them — the
  //      shell's own level meters and a platform's always-recording processing
  //      are not an app using the microphone. The camera has no service of its
  //      own, so probe /dev/video holders.
  readonly property var audioNodes: Pipewire.nodes ? Pipewire.nodes.values : []
  readonly property var audioNodeNames: {
    var names = []
    for (var i = 0; i < audioNodes.length; i++)
      if (audioNodes[i] && audioNodes[i].name) names.push(String(audioNodes[i].name))
    return names
  }
  readonly property bool micOn: {
    for (var i = 0; i < audioNodes.length; i++) {
      var node = audioNodes[i]
      if (!node || !node.isStream || node.isSink !== false) continue
      if (Commons.AudioNodes.isShellLevelMeter(String(node.name || ""))) continue
      if (Commons.AudioNodes.platformHides(String(node.name || ""), audioNodeNames)) continue
      if (node.audio && node.audio.muted) continue
      return true
    }
    return false
  }
  property bool camOn: false
  Process {
    id: camProc
    command: ["sh", "-c", "fuser /dev/video* >/dev/null 2>&1"]
    onExited: function(code) { root.camOn = code === 0 }
  }
  Timer {
    interval: 3000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!camProc.running) camProc.running = true
  }

  // ---- Status: the bar's indicators, world clocks and weather.
  property bool stDnd: false
  property bool stNight: false
  property bool stAwake: false
  property bool stSudo: false
  property bool stRec: false
  property int stRem: 0
  property var clocks: []
  property var clockOffsets: []
  property var barClockZones: []
  property string weather: ""
  property var weatherReport: null
  property bool weatherLoading: false
  property bool weatherRefreshPending: false
  property bool weatherRequestTracking: false
  property string weatherRequestUrl: ""
  property string weatherRequestLocationQuery: ""
  property string weatherRequestCountry: ""
  property string weatherRequestUnit: ""
  property string weatherRequestLocale: ""
  property string weatherError: ""
  property string weatherLocationRaw: ""
  property string weatherUnit: ""
  property var agentRows: []
  property bool agentsLoading: false
  readonly property string usageDir: stateDir + "/omarchy/agents/usage"
  readonly property string weatherLocationQuery: IslandMenus.weatherLocationQuery(weatherLocationRaw)
  readonly property string weatherCountry: IslandMenus.weatherCountry(weatherLocationRaw)
  readonly property string weatherUrl: "https://wttr.in/" + weatherLocationQuery + "?format=j1"
  readonly property var configuredClockZones: settings && Array.isArray(settings.clocks)
    ? settings.clocks.filter(function(c) { return c && typeof c.tz === "string" && /^[A-Za-z0-9_+\-\/]+$/.test(c.tz) }).slice(0, 3) : []
  // The island's own clocks win; with none configured, follow the Elsewhen
  // widget already on the bar so the menu is never empty for no reason.
  readonly property var clockZones: configuredClockZones.length > 0 ? configuredClockZones : barClockZones
  readonly property var clockLabels: clockZones.map(function(c) { return String(c.label || c.tz.split("/").pop()) })
  readonly property bool weatherEnabled: !!(settings && settings.weather === true)
  readonly property string weatherMeasurementLocale:
    Quickshell.env("LC_ALL") || Quickshell.env("LC_MEASUREMENT") || Quickshell.env("LANG") || Qt.locale().name
  function weatherImperial(raw) {
    return IslandMenus.useImperial(weatherMeasurementLocale,
      weatherCountry || IslandMenus.weatherReportCountry(raw), weatherUnit)
  }
  function refreshWeatherIfShown() {
    if (root.weatherEnabled || (root.settingsMenuOpen && root.settingsFocus === "weather")) root.refreshWeather(true)
  }
  onWeatherUrlChanged: refreshWeatherIfShown()
  onWeatherCountryChanged: refreshWeatherIfShown()
  onWeatherUnitChanged: refreshWeatherIfShown()
  onWeatherEnabledChanged: refreshWeatherIfShown()
  readonly property var weatherDetails: {
    var r = weatherReport
    if (!r) return []
    return [
      { label: strings.t("weather.feels"), value: r.feels || "—" },
      { label: strings.t("weather.humidity"), value: r.humidity || "—" },
      { label: strings.t("weather.wind"), value: r.wind || "—" },
      { label: strings.t("weather.rain"), value: r.precip || "—" }
    ]
  }
  readonly property var weatherDays: weatherReport && Array.isArray(weatherReport.days) ? weatherReport.days : []
  readonly property string weatherMenuStatus: {
    if (!weatherReport) return weatherLoading ? strings.t("weather.updating") : (weatherError !== "" ? weatherError : "—")
    var status = (weatherReport.location !== "" ? weatherReport.location + " · " : "") + weatherReport.condition
    return weatherError !== "" ? status + " · " + weatherError : status
  }
  readonly property var clockRows: {
    var out = []
    var localOffset = -new Date().getTimezoneOffset()
    var now = clock.date
    out.push({
      label: strings.t("clocks.local"),
      time: Qt.formatTime(now, "HH:mm"),
      sub: Qt.formatDate(now, "ddd, d MMM"),
      offset: "", day: now.getHours() >= 6 && now.getHours() < 18
    })
    for (var i = 0; i < clockZones.length; i++) {
      var time = i < clocks.length ? String(clocks[i] || "") : ""
      out.push({
        label: clockLabels[i] || String(clockZones[i].tz).split("/").pop(),
        time: time,
        sub: clockZones[i].tz,
        offset: IslandMenus.offsetLabel(clockOffsets[i], localOffset),
        day: IslandMenus.isDayTime(time)
      })
    }
    return out
  }
  readonly property string clocksMenuStatus: clockZones.length > 0
    ? strings.tn("clocks.count", clockZones.length).arg(clockZones.length)
    : strings.t("clocks.empty")
  readonly property bool agentsAlert: IslandMenus.anyLimitNear(agentRows)
  readonly property string agentsMenuStatus: agentRows.length > 0
    ? strings.tn("agents.count", agentRows.length).arg(agentRows.length) + " · "
      + IslandMenus.formatTokens(IslandMenus.totalToday(agentRows)) + " " + strings.t("agents.today")
    : (agentsLoading ? strings.t("agents.reading") : strings.t("agents.empty"))
  readonly property var statusItems: [
    { kind: "dnd", label: "Silence notifications", glyph: "󰂛", on: stDnd, urgent: false },
    { kind: "night", label: "Night light", glyph: "󰔎", on: stNight, urgent: false },
    { kind: "awake", label: "Stay awake", glyph: "󰅶", on: stAwake, urgent: false },
    { kind: "sudo", label: "Passwordless sudo", glyph: "󰟵", on: stSudo, urgent: true },
    { kind: "rec", label: "Screen recording", glyph: "󰻂", on: stRec, urgent: true },
    { kind: "rem", label: "Reminders", glyph: "󰢌", on: stRem > 0, urgent: false }
  ]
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
        var offsets = []
        text.split("\n").forEach(function(l) {
          if (l.indexOf("rec=") === 0) root.stRec = l.slice(4) === "1"
          else if (l.indexOf("rem=") === 0) root.stRem = parseInt(l.slice(4)) || 0
          else if (l.indexOf("tz=") === 0) {
            var parts = l.slice(3).split("|")
            tz.push(parts[0] || "")
            offsets.push(parts[1] || "")
          }
          else if (l.indexOf("dnd=") === 0) root.stDnd = l.slice(4) === "on"
          else if (l.indexOf("night=") === 0) root.stNight = l.slice(6) === "true"
          else if (l.indexOf("awake=") === 0) root.stAwake = l.slice(6) === "true"
        })
        root.clocks = tz
        root.clockOffsets = offsets
      }
    }
  }
  Process {
    id: sudoProc
    command: ["omarchy-sudo-passwordless", "--active"]
    onExited: function(code) { root.stSudo = code === 0 }
  }
  FileView {
    id: weatherLocationFile
    path: (Quickshell.env("HOME") || root.homeDir) + "/.local/state/omarchy/settings/weather.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.weatherLocationRaw = text()
    onLoadFailed: root.weatherLocationRaw = ""
    onFileChanged: reload()
  }
  Process {
    id: weatherProc
    command: [root.fetchScript, String(root.weatherMaxBytes), root.weatherUrl]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyWeather(text)
    }
    onExited: {
      root.weatherLoading = false
      root.weatherRequestTracking = false
      if (root.weatherRefreshPending) {
        root.weatherRefreshPending = false
        Qt.callLater(function() { root.refreshWeather(true) })
      }
    }
  }
  function applyWeather(raw) {
    if (root.weatherRequestTracking
        && (root.weatherRequestUrl !== root.weatherUrl
          || root.weatherRequestLocationQuery !== root.weatherLocationQuery
          || root.weatherRequestCountry !== root.weatherCountry
          || root.weatherRequestUnit !== root.weatherUnit
          || root.weatherRequestLocale !== root.weatherMeasurementLocale)) return
    var report = null
    try { report = IslandMenus.parseWttrReport(raw, root.weatherImperial(raw), Date.now()) } catch (e) { report = null }
    if (report) {
      root.weatherReport = report
      root.weather = report.temp
      root.weatherError = ""
    } else {
      root.weatherError = strings.t("weather.unavailable")
    }
    root.weatherLoading = false
  }
  function refreshWeather(force) {
    if (weatherProc.running) {
      if (force) root.weatherRefreshPending = true
      return
    }
    if (!force && !root.weatherEnabled && !(root.settingsMenuOpen && root.settingsFocus === "weather")) return
    root.weatherRequestUrl = root.weatherUrl
    root.weatherRequestLocationQuery = root.weatherLocationQuery
    root.weatherRequestCountry = root.weatherCountry
    root.weatherRequestUnit = root.weatherUnit
    root.weatherRequestLocale = root.weatherMeasurementLocale
    root.weatherRequestTracking = true
    root.weatherLoading = true
    weatherProc.running = true
  }
  // Every stock-collector record is local; read it and start nothing. Keep
  // valid providers even when another file is absent, empty or mid-write.
  Process {
    id: agentsProc
    command: ["sh", "-c",
      "for file in \"$1\"/*.json; do [ -e \"$file\" ] || continue; rendered=$(jq -c . \"$file\" 2>/dev/null) && printf '%s\\n' \"$rendered\" || :; done | jq -s '.' 2>/dev/null",
      "sh", root.usageDir]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyAgents(text)
    }
    onExited: root.agentsLoading = false
  }
  function applyAgents(raw) {
    var rows = []
    try { rows = IslandMenus.parseAgents(raw) } catch (e) { rows = [] }
    root.agentRows = rows
    root.agentsLoading = false
  }
  function refreshAgents() {
    if (agentsProc.running) return
    root.agentsLoading = true
    agentsProc.running = true
  }
  function refreshStatus() { if (!statusProc.running) statusProc.running = true }
  Timer { interval: 30000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshStatus() }
  Timer { interval: 1800000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshWeather(false) }
  Timer { interval: 300000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshAgents() }
  Timer {
    interval: 60000
    running: root.settingsMenuOpen && root.settingsFocus === "agents"
    repeat: true
    onTriggered: root.refreshAgents()
  }
  Timer { id: sudoRecheck; interval: 4000; onTriggered: if (!sudoProc.running) sudoProc.running = true }
  Component.onCompleted: {
    sudoProc.running = true
    refreshAgents()
    if (!shotProc.running) shotProc.running = true
    // Fetch Omarchy's command catalog before the launcher is opened: scanning
    // the installed command metadata takes long enough to otherwise show only
    // file and web results during the first search.
    if (!launcherCommandsProc.running) launcherCommandsProc.running = true
  }
  function syncWifiScanner() {
    if (wifiDevice) wifiDevice.scannerEnabled = hovered || (settingsMenuOpen && settingsFocus === "wifi")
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
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: wifiConnectProc.errText = text }
    onStarted: {
      if (pendingPassword !== "") write(pendingPassword + "\n")
      pendingPassword = ""
    }
    onExited: function(code) {
      if (!root.wifiPromptBusy) return
      if (!root.hovered) {
        root.wifiPromptBusy = false
        root.closeSettingsMenu()
        return
      }
      if (code !== 0) {
        console.warn("island: wifi connect failed:", String(errText || "").trim())
        root.wifiConnectFailed()
        return
      }
      wifiVerifyProc.running = true
    }
  }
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

  // ---- System glance: /proc is read directly, only while page 2 is visible.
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
  function rate(bytes) { return SystemModel.rate(bytes) }
  FileView {
    id: statFile
    path: "/proc/stat"
    printErrors: false
    onLoaded: {
      var current = SystemModel.cpu(text())
      if (!current) return
      if (root.lastCpu) {
        root.cpuNow = SystemModel.cpuUsage(root.lastCpu, current)
        root.cpuHist = root.pushHist(root.cpuHist, root.cpuNow)
      }
      root.lastCpu = current
    }
  }
  FileView {
    id: memFile
    path: "/proc/meminfo"
    printErrors: false
    onLoaded: root.memNow = SystemModel.memory(text())
  }
  FileView {
    id: netFile
    path: "/proc/net/dev"
    printErrors: false
    onLoaded: {
      var n = SystemModel.network(text())
      var now = Date.now()
      if (root.lastNet && now > root.lastNetAt) {
        var secs = (now - root.lastNetAt) / 1000
        root.rxRate = Math.max(0, (n[0] - root.lastNet[0]) / secs)
        root.txRate = Math.max(0, (n[1] - root.lastNet[1]) / secs)
        root.netHist = root.pushHist(root.netHist, root.rxRate + root.txRate)
      }
      root.lastNet = n
      root.lastNetAt = now
    }
  }
  Timer {
    interval: 1500
    repeat: true
    running: root.expanded && root.page === 2
    triggeredOnStart: true
    onTriggered: { statFile.reload(); memFile.reload(); netFile.reload() }
  }
  // `omarchy-shell io.github.kushalmeghani1644.island <fn>`: drive and inspect
  // the island from scripts.
  ShellIpc {
    target: "io.github.kushalmeghani1644.island"
    function press(kind: string): string { root.pressStatus(kind); return "ok" }
    function media(action: string): string {
      var p = root.player
      if (!p) return "none"
      if (action === "prev") p.previous()
      else if (action === "next") p.next()
      else p.togglePlaying()
      return "ok"
    }
    function expand(on: string): string { root.forcedOpen = on === "1"; return "ok" }
    function setOpacity(v: string): string {
      var f = parseFloat(v)
      if (isNaN(f)) return "invalid"
      root.saveOpacity(Math.max(0.3, Math.min(1, f)))
      return "ok"
    }
    function setPage(n: string): string { root.page = Math.max(0, Math.min(root.pageCount - 1, parseInt(n) || 0)); return "ok" }
    function menu(section: string): string {
      var s = String(section || "")
      if (root.menuSections.indexOf(s) < 0) return "invalid"
      root.toggleSettingsMenu(s)
      return root.settingsMenuOpen ? root.settingsFocus : "closed"
    }
    function lyrics(): string { return root.openLyricsPage() }
    function launcher(): string {
      root.toggleLauncher()
      return root.launcherOpen ? "open" : "closed"
    }
    function terminal(): string { root.toggleTerminal(); return root.terminalOpen ? "open" : "closed" }
    function terminalOpen(): string { root.openTerminal(); return "ok" }
    function terminalClose(): string { root.closeTerminal(); return "ok" }
    function terminalKill(): string { root.killTerminal(); return "ok" }
    function terminalCancel(): string { root.cancelTerminal(); return "ok" }
    function terminalClear(): string { root.clearTerminal(); return "ok" }
    function terminalState(): string {
      return JSON.stringify({ open: root.terminalOpen, running: root.terminalRunning, status: root.terminalStatus,
        background: root.terminalBackgroundCount, backgroundAlive: root.terminalBackgroundAlive,
        backgroundRunning: root.terminalBackgroundRunning, commands: root.terminalBackgroundCommands,
        confirm: root.terminalConfirm, error: root.terminalError, columns: root.terminalColumns, rows: root.terminalRows })
    }
    function search(query: string): string {
      root.openLauncher(String(query || ""))
      return "ok"
    }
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
        menuSwitching: root.menuSwitching, pendingSettingsFocus: root.pendingSettingsFocus,
        pendingLyricsPage: root.pendingLyricsPage, switchTimerRunning: settingsMenuSwitchTimer.running,
        settingsContext: root.settingsContextOpen, settingsKind: root.settingsContextKind,
        wifiPrompt: root.wifiPromptOpen, wifiPromptSsid: root.wifiPromptSsid,
         wifiPromptBusy: root.wifiPromptBusy, wifiPromptError: root.wifiPromptError,
         launcher: root.launcherOpen, launcherQuery: root.launcherQuery,
         launcherIndex: root.launcherIndex, launcherResults: root.launcherResults.length,
         launcherSearching: root.launcherSearching,
        launcherFiles: root.launcherFileResults.length,
        trayMenu: root.trayMenuOpen, trayTitle: root.trayMenuTitle, trayDepth: root.trayMenuDepth,
        tray: root.trayItems.map(function(t) { return String(t.id || "") }),
        zone: [Math.round(hitZone.x), Math.round(hitZone.y), Math.round(hitZone.width), Math.round(hitZone.height)],
        pillH: Math.round(pill.height),
        controls: root.panelControls.map(function(c) { return c.id }),
        widgets: root.barWidgets.map(function(w) { return w.id }) })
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
    Quickshell.execDetached(["sh", "-c", "sleep 0.4; exec \"$@\"", "sh"].concat(cmd))
  }

  // ---- Launcher: one field for applications, files/folders and the web.
  //      Omarchy's menu tree and apps are live sources; files come from
  //      search.sh on a short debounce; the last row searches the web.
  readonly property var launcherResults: {
    var query = root.launcherQuery.trim()
    if (root.launcherMenuView) return root.embeddedMenuResults(query)
    var out = []
    var apps = DesktopEntries.applications ? DesktopEntries.applications.values : []
    var appLibrary = root.shell ? root.shell.appLibrary : null
    var matches = LauncherModel.rankApps(apps, query, query === "" ? 10 : 6,
      appLibrary && typeof appLibrary.isHiddenEntry === "function"
        ? function(entry) { return appLibrary.isHiddenEntry(entry) } : null)
    for (var i = 0; i < matches.length; i++) {
      var entry = matches[i]
      out.push({
        key: "app:" + String(entry.id || ""),
        kind: "app",
        title: String(entry.name || entry.id || ""),
        subtitle: String(entry.genericName || entry.comment || strings.t("launcher.application")),
        icon: String(entry.icon || ""),
        entry: entry
      })
    }
    if (query === "") {
      out.push({
        key: "menu-root",
        kind: "menu-root",
        title: strings.t("launcher.omarchyMenu"),
        subtitle: strings.t("launcher.omarchyMenuHint"),
        glyph: "󰍜",
        menuId: "root"
      })
      return out
    }

    if (LauncherModel.queryHasWord(query, "menu") || query.trim().toLowerCase() === "omarchy") {
      out.unshift({
        key: "menu-root",
        kind: "menu-root",
        title: strings.t("launcher.omarchyMenu"),
        subtitle: strings.t("launcher.omarchyMenuHint"),
        glyph: "󰍜",
        menuId: "root"
      })
    }

    var menuItems = root.rankLauncherMenuMatches(query, 8)
    for (var m = 0; m < menuItems.length; m++) {
      var menuMatch = menuItems[m]
      out.push({
        key: "menu-entry:" + String(menuMatch.row.itemId),
        kind: "menu-entry",
        title: menuMatch.row.path,
        subtitle: menuMatch.row.detail || menuMatch.entry.description || strings.t("launcher.omarchyMenuHint"),
        glyph: menuMatch.row.icon || menuMatch.entry.icon
          || (menuMatch.entry.kind === "action" ? "󰐊" : "󰍜"),
        iconFont: menuMatch.row.iconFont || menuMatch.entry.iconFont || "",
        appIcon: menuMatch.row.appIcon || "",
        menuId: menuMatch.entry.id,
        menuRow: menuMatch.row
      })
    }

    var commands = LauncherModel.rankCommands(root.launcherCommands, query, 6)
    for (var c = 0; c < commands.length; c++) {
      var command = commands[c]
      out.push({
        key: "command:" + String(command.route),
        kind: "command",
        title: String(command.route),
        subtitle: String(command.summary || "") + (command.args ? " · " + command.args : ""),
        glyph: "󰆍",
        command: command
      })
    }

    if (LauncherModel.isUrl(query)) {
      var address = LauncherModel.normalizeUrl(query)
      out.unshift({
        key: "url:" + address,
        kind: "url",
        title: address,
        subtitle: strings.t("launcher.openAddress"),
        glyph: "󰖟",
        url: address
      })
    }

    var files = root.launcherFileResults || []
    for (var j = 0; j < files.length && j < 8; j++) {
      var file = files[j]
      out.push({
        key: (file.isDir ? "folder:" : "file:") + file.path,
        kind: file.isDir ? "folder" : "file",
        title: file.title,
        subtitle: file.subtitle,
        glyph: file.isDir ? "󰉋" : "󰈔",
        path: file.path
      })
    }

    if (query.indexOf("/") < 0 && query.indexOf("~") !== 0) {
      out.push({
        key: "web:search",
        kind: "web",
        title: strings.t("launcher.webSearch").arg(query),
        subtitle: strings.t("launcher.webHint"),
        glyph: "󰖟",
        url: LauncherModel.searchUrl(query)
      })
    }
    return out
  }

  function rankLauncherMenuMatches(query, limit) {
    var out = []
    if (!root.launcherMenuGuardsReady || !root.launcherMenuItemsById) return out
    var needle = String(query || "").trim()
    if (!needle) return out
    var active = root.launcherMenuView ? root.launcherMenuActive : "root"
    for (var i = 0; i < root.launcherMenuItemOrder.length; i++) {
      var entry = root.launcherMenuItemsById[root.launcherMenuItemOrder[i]]
      if (!entry || entry.id === "root"
          || !OmarchyMenuModel.isDescendantOf(root.launcherMenuItemsById, entry.id, active)) continue
      var visible = OmarchyMenuModel.isVisible(root.launcherMenuItemsById,
        root.launcherMenuItemOrder, root.launcherMenuWhen, entry)
      if (!visible || OmarchyMenuModel.isDisabled(root.launcherMenuDisabled, entry)
          || !OmarchyMenuModel.matchesQuery(entry, needle, true)) continue
      var detail = OmarchyMenuModel.parentPathFor(root.launcherMenuItemsById, entry.id)
      var row = OmarchyMenuModel.displayRow(root.launcherMenuItemsById,
        root.launcherMenuItemOrder, root.launcherMenuChecked,
        root.launcherMenuDisabled, entry, detail,
        OmarchyMenuModel.searchScore(root.launcherMenuItemsById, entry, needle), "")
      out.push({ entry: entry, row: row })
    }
    out.sort(function(a, b) {
      if (a.row.score !== b.row.score) return a.row.score - b.row.score
      return String(a.row.path).localeCompare(String(b.row.path))
    })
    return out.slice(0, Math.max(0, Number(limit) || 0))
  }

  function embeddedMenuResults(query) {
    if (root.launcherMenuMode === "keybindings") {
      if (!root.launcherKeybindingsLoaded) return [{
        key: "menu:keybindings-loading", kind: "menu-info",
        title: strings.t("launcher.keybindingsLoading"), subtitle: "", glyph: "󰔟"
      }]
      var keybindings = []
      var keyQuery = String(query || "").trim().toLowerCase()
      for (var k = 0; k < root.launcherKeybindings.length; k++) {
        var binding = root.launcherKeybindings[k]
        if (keyQuery && String(binding.label || "").toLowerCase().indexOf(keyQuery) < 0) continue
        keybindings.push({
          key: "keybinding:" + k, kind: "menu-keybinding",
          title: binding.label, subtitle: strings.t("launcher.keybindingRun"),
          glyph: "󰌌", keybinding: binding
        })
      }
      return keybindings
    }
    if (!root.launcherMenuGuardsReady) {
      return [{
        key: "menu:loading",
        kind: "menu-info",
        title: strings.t("launcher.omarchyMenuLoading"),
        subtitle: "",
        glyph: "󰔟"
      }]
    }
    var out = []
    var active = root.launcherMenuItemsById[root.launcherMenuActive]
      ? root.launcherMenuActive : "root"
    if (query) {
      var matches = root.rankLauncherMenuMatches(query, 80)
      for (var m = 0; m < matches.length; m++) {
        var found = matches[m]
        out.push({
          key: "menu-row:" + found.entry.id,
          kind: "menu-row",
          title: found.row.label,
          subtitle: found.row.detail || found.entry.description || found.row.path,
          glyph: found.row.icon || (found.entry.kind === "menu" ? "󰍜" : "󰐊"),
          iconFont: found.row.iconFont || "",
          appIcon: found.row.appIcon || "",
          childCount: found.row.childCount,
          menuId: found.entry.id,
          menuEntry: found.entry,
          disabled: found.row.disabled
        })
      }
      return out
    }

    var altIds = OmarchyMenuModel.altVariantIds(root.launcherMenuItemsById, root.launcherMenuItemOrder)
    for (var i = 0; i < root.launcherMenuItemOrder.length; i++) {
      var entry = root.launcherMenuItemsById[root.launcherMenuItemOrder[i]]
      if (!entry || entry.parent !== active || altIds[entry.id]) continue
      if (!OmarchyMenuModel.isVisible(root.launcherMenuItemsById,
          root.launcherMenuItemOrder, root.launcherMenuWhen, entry)) continue
      var displayed = root.launcherMenuAltHeld
        ? OmarchyMenuModel.altVariant(root.launcherMenuItemsById,
          root.launcherMenuWhen, root.launcherMenuDisabled, entry) || entry
        : entry
      var row = OmarchyMenuModel.displayRow(root.launcherMenuItemsById,
        root.launcherMenuItemOrder, root.launcherMenuChecked,
        root.launcherMenuDisabled, displayed, displayed.description, displayed.order, "")
      out.push({
        key: "menu-row:" + displayed.id,
        kind: displayed.kind === "app" ? "menu-app" : "menu-row",
        title: row.label,
        subtitle: query || displayed.snapshotTitle ? row.detail : "",
        glyph: row.icon || (row.childCount > 0 ? "󰍜" : "󰐊"),
        iconFont: row.iconFont || "",
        appIcon: row.appIcon || "",
        childCount: row.childCount,
        menuId: displayed.id,
        menuEntry: displayed,
        disabled: row.disabled
      })
    }
    return out
  }

  function launcherMenuTitle() {
    if (root.launcherMenuMode === "keybindings")
      return strings.t("launcher.keybindingsTitle")
    var entry = root.launcherMenuItemsById[root.launcherMenuActive]
    return entry ? (entry.title || entry.label || "Go") : "Go"
  }

  function launcherMenuCanGoBack() {
    return root.launcherMenuView && root.launcherMenuMode !== "keybindings"
      && root.launcherMenuActive !== "root"
  }

  function enterLauncherMenu(id, pushHistory) {
    var target = root.launcherMenuItemsById[id]
    if (!target && id !== "root") id = "root"
    target = root.launcherMenuItemsById[id]
    if (target && target.kind === "link") id = target.target || "root"
    if (pushHistory && id !== root.launcherMenuActive)
      root.launcherMenuStack = root.launcherMenuStack.concat([root.launcherMenuActive])
    root.launcherMenuView = true
    root.launcherMenuActive = id || "root"
    root.launcherQuery = ""
    if (launcherInput) launcherInput.text = ""
    root.launcherIndex = 0
    var providerEntry = root.launcherMenuItemsById[root.launcherMenuActive]
    if (providerEntry && providerEntry.provider && providerEntry.provider !== "apps") {
      var loaded = ({})
      for (var key in root.launcherMenuProvidersLoaded) loaded[key] = root.launcherMenuProvidersLoaded[key]
      delete loaded[root.launcherMenuActive]
      root.launcherMenuProvidersLoaded = loaded
    }
    root.loadLauncherMenuProvider(root.launcherMenuActive)
    Qt.callLater(function() { if (root.launcherOpen && launcherInput) launcherInput.forceActiveFocus() })
  }

  function enterLauncherKeybindings() {
    root.launcherMenuView = true
    root.launcherMenuMode = "keybindings"
    root.launcherMenuActive = "root"
    root.launcherMenuStack = []
    root.launcherQuery = ""
    if (launcherInput) launcherInput.text = ""
    root.launcherIndex = 0
    if (!root.launcherKeybindingsLoaded && !launcherKeybindingsProc.running)
      launcherKeybindingsProc.running = true
    Qt.callLater(function() { if (root.launcherOpen && launcherInput) launcherInput.forceActiveFocus() })
  }

  function backLauncherMenu() {
    if (root.launcherMenuStack.length > 0) {
      var previous = root.launcherMenuStack[root.launcherMenuStack.length - 1]
      root.launcherMenuStack = root.launcherMenuStack.slice(0, -1)
      root.enterLauncherMenu(previous, false)
      return true
    }
    var current = root.launcherMenuItemsById[root.launcherMenuActive]
    if (current && current.parent && current.parent !== "root") {
      root.enterLauncherMenu(current.parent, false)
      return true
    }
    return false
  }

  function launcherMenuProviderSpec(name) {
    if (name === "fonts") return {
      script: "current=$(omarchy-font-current 2>/dev/null); omarchy-font-list 2>/dev/null | while read -r f; do [[ -z $f ]] && continue; printf '%s\\t%s\\t%s\\n' \"$f\" \"$f\" \"$current\"; done"
    }
    if (name === "power-profiles") return {
      script: "current=$(powerprofilesctl get 2>/dev/null); omarchy-powerprofiles-list 2>/dev/null | while read -r p; do [[ -z $p ]] && continue; printf '%s\\t%s\\t%s\\n' \"$p\" \"$p\" \"$current\"; done"
    }
    if (name === "kernels") return {
      script: "current=$(omarchy-kernel get 2>/dev/null); omarchy-kernel list 2>/dev/null | while read -r k; do [[ -z $k ]] && continue; printf '%s\\t%s\\t%s\\n' \"$k\" \"$k\" \"$current\"; done"
    }
    if (name === "snapshots") return {
      script: "[[ $(omarchy-boot-backend) == systemd-boot ]] || exit 0; omarchy-snapshot list 2>/dev/null | while IFS=$'\\t' read -r n title; do [[ -z $n ]] && continue; printf '%s\\t%s\\t\\n' \"$title\" \"$n\"; done"
    }
    if (name === "languages") return {
      script: "current=$(omarchy-language 2>/dev/null); omarchy-language list 2>/dev/null | while IFS=$'\\t' read -r name code english; do [[ -z $code ]] && continue; printf '%s\\t%s\\t%s\\t%s\\n' \"$name\" \"$code\" \"$current\" \"$english\"; done"
    }
    return null
  }

  function launcherMenuShellQuote(value) {
    return "'" + String(value || "").replace(/'/g, "'\\''") + "'"
  }

  function launcherProviderAction(provider, value) {
    var quoted = root.launcherMenuShellQuote(value)
    if (provider === "fonts") return "omarchy-font-set " + quoted
    if (provider === "power-profiles") return "omarchy-powerprofiles-set autodetect " + quoted
    if (provider === "kernels") return "omarchy-kernel set " + quoted
    if (provider === "snapshots") return "omarchy-launch-floating-terminal-with-presentation omarchy-snapshot boot " + quoted
    if (provider === "languages") return "omarchy-language " + quoted
    return ""
  }

  function launcherProviderIcon(provider) {
    if (provider === "fonts") return ""
    if (provider === "power-profiles") return "󰾆"
    if (provider === "kernels") return ""
    if (provider === "snapshots") return "󰁯"
    if (provider === "languages") return "󰗊"
    return ""
  }

  function launcherProviderLabel(provider, value) {
    if (provider === "power-profiles") {
      if (value === "power-saver") return strings.t("menu.powerProfilePowerSaver")
      if (value === "balanced") return strings.t("menu.powerProfileBalanced")
      if (value === "performance") return strings.t("menu.powerProfilePerformance")
    }
    return value
  }

  function loadLauncherMenuProvider(id) {
    var entry = root.launcherMenuItemsById[id]
    if (!entry || !entry.provider) return
    if (entry.provider === "apps") {
      var appLibrary = root.shell ? root.shell.appLibrary : null
      if (!appLibrary || typeof appLibrary.sortedEntries !== "function") return
      var appRows = []
      var sorted = appLibrary.sortedEntries("")
      for (var i = 0; i < sorted.length; i++) {
        var desktop = sorted[i].entry
        var appId = String(desktop && desktop.id || "")
        if (!appId) continue
        var subtext = appLibrary.entrySubtext(desktop)
        var aliases = subtext ? [subtext] : []
        try {
          if (desktop.keywords && typeof desktop.keywords.join === "function")
            aliases = aliases.concat(desktop.keywords)
        } catch (e) { }
        appRows.push({
          id: "apps." + appId, parent: "apps", kind: "app",
          icon: "", iconFont: "", appIcon: String(desktop.icon || ""),
          appId: appId, label: appLibrary.entryName(desktop), title: "",
          target: "", description: subtext, action: "", provider: "",
          aliases: aliases, searchTerms: [], when: "", checked: "",
          disabled: "", order: 0
        })
      }
      var mergedApps = OmarchyMenuModel.mergeAppRows(root.launcherMenuItemsById,
        root.launcherMenuItemOrder, appRows)
      root.launcherMenuItemsById = mergedApps.items
      root.launcherMenuItemOrder = mergedApps.itemOrder
      root.markLauncherMenuProviderLoaded(id)
      return
    }
    var spec = root.launcherMenuProviderSpec(entry.provider)
    if (!spec) return
    if (launcherMenuProviderProc.running) {
      if (root.launcherMenuProviderQueue.indexOf(id) < 0)
        root.launcherMenuProviderQueue = root.launcherMenuProviderQueue.concat([id])
      return
    }
    root.markLauncherMenuProviderLoaded(id)
    launcherMenuProviderProc.menuId = id
    launcherMenuProviderProc.provider = entry.provider
    launcherMenuProviderProc.command = ["bash", "-lc", spec.script]
    launcherMenuProviderProc.collected = ""
    launcherMenuProviderProc.running = true
  }

  function markLauncherMenuProviderLoaded(id) {
    var next = ({})
    for (var key in root.launcherMenuProvidersLoaded) next[key] = root.launcherMenuProvidersLoaded[key]
    next[id] = true
    root.launcherMenuProvidersLoaded = next
  }

  function mergeLauncherMenuProviderRows(raw, id, provider) {
    var lines = String(raw || "").split("\n")
    var rows = []
    var used = ({})
    for (var i = 0; i < lines.length; i++) {
      var parts = lines[i].trim().split("\t")
      var rawLabel = parts[0] || ""
      if (!rawLabel) continue
      var value = parts[1] || rawLabel
      var current = parts[2] || ""
      var labelParts = provider === "snapshots"
        ? OmarchyMenuModel.snapshotTitleParts(rawLabel) : [rawLabel, ""]
      var label = root.launcherProviderLabel(provider, labelParts[0])
      if (!label) continue
      var rowId = id + "." + OmarchyMenuModel.slugify(value)
      while (used[rowId] || root.launcherMenuItemsById[rowId]) rowId += "-"
      used[rowId] = true
      rows.push({
        id: rowId, parent: id, kind: "action",
        icon: value === current ? "✓" : root.launcherProviderIcon(provider),
        iconFont: "", label: label, title: "", target: "",
        description: labelParts[1], snapshotTitle: provider === "snapshots" ? rawLabel : "",
        action: root.launcherProviderAction(provider, value), provider: "",
        aliases: [], searchTerms: (parts[3] ? [parts[3]] : [])
          .concat(label !== rawLabel ? [rawLabel] : []),
        when: "", checked: "", disabled: "", order: root.launcherMenuItemOrder.length
      })
    }
    var merged = OmarchyMenuModel.swapProviderRows(root.launcherMenuItemsById,
      root.launcherMenuItemOrder, id, rows)
    root.launcherMenuItemsById = merged.items
    root.launcherMenuItemOrder = merged.itemOrder
    root.evaluateLauncherMenuGuards()
  }

  function loadLauncherMenuProvidersForSearch(query) {
    if (!String(query || "").trim() || !root.launcherMenuGuardsReady) return
    for (var i = 0; i < root.launcherMenuItemOrder.length; i++) {
      var entry = root.launcherMenuItemsById[root.launcherMenuItemOrder[i]]
      if (!entry || !entry.provider || root.launcherMenuProvidersLoaded[entry.id]) continue
      if (OmarchyMenuModel.isVisible(root.launcherMenuItemsById,
          root.launcherMenuItemOrder, root.launcherMenuWhen, entry))
        root.loadLauncherMenuProvider(entry.id)
    }
  }

  function activateLauncherMenuEntry(entry) {
    if (!entry || !root.launcherMenuGuardsReady) return
    if (entry.when && root.launcherMenuWhen[entry.id] === false) return
    if (OmarchyMenuModel.isDisabled(root.launcherMenuDisabled, entry)) return
    if (entry.kind === "menu" || entry.kind === "link") {
      root.enterLauncherMenu(entry.target || entry.id, true)
      return
    }
    if (entry.kind === "app") {
      var appLibrary = root.shell ? root.shell.appLibrary : null
      root.closeLauncher()
      if (appLibrary && typeof appLibrary.launch === "function")
        appLibrary.launch(entry.appId, entry.label)
      return
    }
    root.runLauncherMenuAction(entry.id, entry.action)
  }

  function runLauncherMenuAction(id, action) {
    var command = String(action || "")
    if (!command) return
    root.closeLauncher()
    var summon = OmarchyMenuModel.summonAction(command)
    if (summon) {
      if (summon.id === "omarchy.menu") {
        var payload = ({})
        try { payload = JSON.parse(summon.payload || "{}") } catch (e) { payload = ({}) }
        root.openLauncher("")
        if (payload.mode === "keybindings") root.enterLauncherKeybindings()
        else root.enterLauncherMenu(payload.initialMenu || payload.menu || "root", false)
        return
      }
      if (root.shell && root.shell.summon(summon.id, summon.payload)) return
    }
    Quickshell.execDetached(["bash", "-lc", command])
  }

  function evaluateLauncherMenuGuards() {
    if (!root.launcherMenuLoaded) return
    if (launcherMenuGuardProc.running) {
      root.launcherMenuGuardsPending = true
      return
    }
    root.launcherMenuGuardsPending = false
    var script = OmarchyMenuModel.guardScript(root.launcherMenuItemsById)
    if (!script) {
      root.launcherMenuWhen = ({})
      root.launcherMenuChecked = ({})
      root.launcherMenuDisabled = ({})
      root.launcherMenuGuardsReady = true
      return
    }
    root.launcherMenuGuardsReady = false
    launcherMenuGuardProc.collected = ""
    launcherMenuGuardProc.command = ["bash", "-lc", script]
    launcherMenuGuardProc.running = true
  }

  // ---- Quick terminal -----------------------------------------------------
  function terminalColorToHex(value) {
    var raw = value && value.toString ? value.toString() : String(value || "")
    return TerminalRender.colorToHex(raw)
  }
  function terminalPalette() {
    var blendedChip = Qt.rgba(root.fg.r * 0.12, root.fg.g * 0.12, root.fg.b * 0.12, 1)
    return {
      fg: terminalColorToHex(root.fg), dim: terminalColorToHex(root.dim), accent: terminalColorToHex(root.accent),
      chip: terminalColorToHex(blendedChip), bg: "#000000", success: terminalColorToHex(root.green),
      urgent: terminalColorToHex(root.urgent), orange: terminalColorToHex(root.orange)
    }
  }
  function terminalSend(message) {
    var line = JSON.stringify(message)
    if (!terminalProcReady || !terminalProc.running) {
      var pending = terminalPendingMessages.slice(); pending.push(line); terminalPendingMessages = pending.slice(-100); return
    }
    terminalProc.write(line + "\n")
  }
  function terminalFlush() {
    if (!terminalProcReady || !terminalProc.running || terminalPendingMessages.length === 0) return
    var pending = terminalPendingMessages.slice(); terminalPendingMessages = []
    for (var i = 0; i < pending.length; i++) terminalProc.write(pending[i] + "\n")
  }
  function terminalResize() {
    var nextColumns = Math.max(20, Math.floor(terminalBodyWidth / terminalCellW))
    var nextRows = Math.max(8, Math.floor(terminalBodyHeight / terminalCellH))
    terminalColumns = nextColumns; terminalRows = nextRows
    terminalSend({ type: "resize", columns: nextColumns, rows: nextRows })
  }
  function handleTerminalMessage(line) {
    var message = null
    try { message = JSON.parse(String(line || "")) } catch (e) { return }
    if (!message || typeof message !== "object") return
    if (message.type === "frame") {
      var nextColumns = Math.max(1, Number(message.columns) || 1)
      var nextRows = Math.max(1, Number(message.rows) || 1)
      var reset = message.full === true || nextRows !== terminalRows || nextColumns !== terminalColumns
        || terminalRowsHtml.length !== nextRows
      terminalColumns = nextColumns; terminalRows = nextRows
      if (reset) {
        var html = []; var backgrounds = []
        for (var i = 0; i < nextRows; i++) { html.push(""); backgrounds.push([]) }
        terminalRowsHtml = html; terminalRowsBackground = backgrounds
      }
      if (Array.isArray(message.lines) && message.lines.length > 0) {
        var nextHtml = terminalRowsHtml.slice()
        var nextBackgrounds = terminalRowsBackground.slice()
        for (var j = 0; j < message.lines.length; j++) {
          var row = message.lines[j]
          if (!row || row.y < 0 || row.y >= nextRows) continue
          nextHtml[row.y] = String(row.h || "")
          nextBackgrounds[row.y] = Array.isArray(row.b) ? row.b : []
        }
        terminalRowsHtml = nextHtml; terminalRowsBackground = nextBackgrounds
      }
      terminalOverlay = message.overlay && Array.isArray(message.overlay.lines) ? message.overlay : null
      terminalDimmed = message.dimmed === true
      terminalCursor = message.cursor || null; terminalStatus = String(message.status || "ready")
      terminalRunning = message.running === true; terminalBackgroundCount = Number(message.background) || 0
      terminalConfirm = message.confirm === true; terminalApplicationCursor = message.applicationCursor === true
      if (terminalRunning) terminalBackgroundAlive = true
      return
    }
    if (message.type === "status") {
      terminalBackgroundAlive = message.alive === true
      terminalBackgroundRunning = message.running === true
      terminalBackgroundCommands = Array.isArray(message.commands) ? message.commands : []
      return
    }
    if (message.type === "copy") {
      var copyText = String(message.text || ""); if (copyText !== "") Quickshell.execDetached(["wl-copy", "--", copyText]); return
    }
    if (message.type === "close") {
      terminalBackgroundAlive = true
      terminalBackgroundRunning = message.running === true
      terminalBackgroundCommands = Array.isArray(message.commands) ? message.commands : []
      closeTerminal(); return
    }
    if (message.type === "kill") { killTerminal(); return }
    if (message.type === "shell-exit") { killTerminal(); return }
    if (message.type === "error") { terminalError = String(message.message || "Terminal renderer error").slice(0, 500); return }
  }
  function openTerminal() {
    if (terminalOpen) return
    if (launcherOpen) closeLauncher(); if (settingsMenuOpen) closeSettingsMenu(); if (trayMenuOpen) closeTrayMenu(); if (wifiPromptOpen) closeWifiPrompt()
    if (menuSwitching) { settingsMenuSwitchTimer.stop(); menuSwitching = false; pendingLyricsPage = false }
    root.endTakeover(); root.peek = false; peekTimer.stop(); leaveTimer.stop()
    terminalOpen = true; terminalError = ""; terminalCursor = null; terminalConfirm = false; root.forcedOpen = true
    terminalFocusPrimeTimer.restart()
    if (!terminalProc.running) terminalProc.running = true
    Qt.callLater(function() { if (terminalOpen) terminalSend({ type: "show" }); if (terminalOpen) terminalResize() })
    Qt.callLater(function() { if (terminalOpen) terminalFocus.forceActiveFocus() })
  }
  function closeTerminal() {
    if (!terminalOpen) return
    terminalOpen = false; terminalCursor = null; terminalConfirm = false; terminalDimmed = false; terminalOverlay = null
    terminalBackgroundAlive = terminalProc.running; terminalStatus = "hidden"
    terminalFocusPrimeTimer.stop()
    if (forcedOpen) forcedOpen = false
    terminalSend({ type: "hide" })
  }
  function toggleTerminal() { if (terminalOpen) closeTerminal(); else openTerminal() }
  function killTerminal() {
    terminalSend({ type: "kill" }); if (terminalProc.running) terminalProc.running = false
    terminalProcReady = false; terminalPendingMessages = []
    terminalRowsHtml = []; terminalRowsBackground = []; terminalOverlay = null; terminalCursor = null; terminalDimmed = false
    terminalRunning = false; terminalBackgroundCount = 0; terminalConfirm = false; terminalStatus = "killed"
    terminalBackgroundAlive = false; terminalBackgroundRunning = false; terminalBackgroundCommands = []
    terminalFocusPrimeTimer.stop()
    terminalOpen = false; if (forcedOpen) forcedOpen = false
  }
  function cancelTerminal() { terminalSend({ type: "cancel" }) }
  function clearTerminal() { terminalSend({ type: "clear" }) }
  function terminalPaste() { if (!clipboardProc.running) clipboardProc.running = true }
  function terminalCopy() { terminalSend({ type: "copy" }) }
  function terminalShortcut(event) {
    var key = event.key, name = ""
    if (key === Qt.Key_Escape) name = "escape"
    else if (key === Qt.Key_Return || key === Qt.Key_Enter) name = "enter"
    else if (key === Qt.Key_Backspace) name = "backspace"; else if (key === Qt.Key_Delete) name = "delete"; else if (key === Qt.Key_Insert) name = "insert"
    else if (key === Qt.Key_Tab) name = "tab"; else if (key === Qt.Key_Backtab) return "shift+tab"
    else if (key === Qt.Key_Left) name = "left"; else if (key === Qt.Key_Right) name = "right"; else if (key === Qt.Key_Up) name = "up"; else if (key === Qt.Key_Down) name = "down"
    else if (key === Qt.Key_Home) name = "home"; else if (key === Qt.Key_End) name = "end"; else if (key === Qt.Key_PageUp) name = "pageup"; else if (key === Qt.Key_PageDown) name = "pagedown"
    else if (key === Qt.Key_Space) name = "space"
    else if (key === Qt.Key_F1) name = "f1"; else if (key === Qt.Key_F2) name = "f2"; else if (key === Qt.Key_F3) name = "f3"; else if (key === Qt.Key_F4) name = "f4"
    else if (key === Qt.Key_F5) name = "f5"; else if (key === Qt.Key_F6) name = "f6"; else if (key === Qt.Key_F7) name = "f7"; else if (key === Qt.Key_F8) name = "f8"
    else if (key === Qt.Key_F9) name = "f9"; else if (key === Qt.Key_F10) name = "f10"; else if (key === Qt.Key_F11) name = "f11"; else if (key === Qt.Key_F12) name = "f12"
    else if (key >= Qt.Key_A && key <= Qt.Key_Z) name = String.fromCharCode(key + 32); else if (key >= Qt.Key_0 && key <= Qt.Key_9) name = String.fromCharCode(key)
    else if (event.text && event.text.length > 0) name = event.text; else return ""
    var parts = []
    if (event.modifiers & Qt.ControlModifier) parts.push("ctrl"); if (event.modifiers & Qt.AltModifier) parts.push("alt")
    if (event.modifiers & Qt.ShiftModifier) parts.push("shift"); parts.push(name)
    return parts.join("+")
  }
  function terminalKeyPressed(event) {
    var key = event.key
    if (key === Qt.Key_Shift || key === Qt.Key_Control || key === Qt.Key_Alt || key === Qt.Key_Meta) { event.accepted = true; return }
    event.accepted = true

    if (terminalConfirm) {
      var confirmName = key === Qt.Key_Escape ? "escape" : key === Qt.Key_Return || key === Qt.Key_Enter ? "enter"
        : key === Qt.Key_Space ? "space" : key === Qt.Key_Up ? "up" : key === Qt.Key_Down ? "down"
        : key === Qt.Key_Left ? "left" : key === Qt.Key_Right ? "right" : key === Qt.Key_Tab ? ((event.modifiers & Qt.ShiftModifier) ? "shift+tab" : "tab") : ""
      if (key === Qt.Key_Escape) terminalSend({ type: "escape" })
      else if (confirmName !== "") terminalSend({ type: "press", shortcut: confirmName })
      else if ((event.modifiers & Qt.ControlModifier) && key === Qt.Key_C) terminalSend({ type: "press", shortcut: "ctrl+c" })
      else if (!(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
        && key >= Qt.Key_A && key <= Qt.Key_Z) terminalSend({ type: "press", shortcut: String.fromCharCode(key + 32) })
      return
    }

    if (key === Qt.Key_Escape) { terminalSend({ type: "escape" }); return }
    var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
    var shift = (event.modifiers & Qt.ShiftModifier) !== 0
    var alt = (event.modifiers & Qt.AltModifier) !== 0
    var meta = (event.modifiers & Qt.MetaModifier) !== 0
    if (ctrl && shift && key === Qt.Key_Q) { root.closeTerminal(); return }
    if (ctrl && shift && key === Qt.Key_C) { terminalCopy(); return }
    if (((ctrl || shift) && key === Qt.Key_V) || key === Qt.Key_Paste || shift && key === Qt.Key_Insert) { terminalPaste(); return }
    if (key === Qt.Key_Copy) { terminalCopy(); return }

    var printable = event.text && event.text.length > 0 && !ctrl && !alt && !meta
      && key !== Qt.Key_Return && key !== Qt.Key_Enter && key !== Qt.Key_Tab && key !== Qt.Key_Backspace && key !== Qt.Key_Escape
    if (printable) { terminalSend({ type: "input", data: event.text }); return }
    if (key === Qt.Key_Space && !ctrl && !alt && !meta) { terminalSend({ type: "input", data: " " }); return }

    var data = terminalKeySequence(event)
    if (data !== "") terminalSend({ type: "input", data: data })
  }
  function terminalModifier(event) {
    return 1 + ((event.modifiers & Qt.ShiftModifier) ? 1 : 0) + ((event.modifiers & Qt.AltModifier) ? 2 : 0) + ((event.modifiers & Qt.ControlModifier) ? 4 : 0)
  }
  function terminalCsi(final, event, code) {
    var modifier = terminalModifier(event)
    if (code === undefined) return modifier === 1 ? (root.terminalApplicationCursor ? "\u001bO" + final : "\u001b[" + final) : "\u001b[1;" + modifier + final
    return modifier === 1 ? "\u001b[" + code + final : "\u001b[" + code + ";" + modifier + final
  }
  function terminalKeySequence(event) {
    var key = event.key, ctrl = (event.modifiers & Qt.ControlModifier) !== 0, shift = (event.modifiers & Qt.ShiftModifier) !== 0, alt = (event.modifiers & Qt.AltModifier) !== 0
    var prefix = alt ? "\u001b" : ""
    if (key === Qt.Key_Return || key === Qt.Key_Enter) return prefix + "\r"
    if (key === Qt.Key_Backspace) return alt ? "\u001b\x7f" : "\x7f"
    if (key === Qt.Key_Delete) return terminalCsi("~", event, 3)
    if (key === Qt.Key_Insert) return terminalCsi("~", event, 2)
    if (key === Qt.Key_Tab) return shift ? "\u001b[Z" : (alt ? "\u001b\t" : "\t")
    if (key === Qt.Key_Backtab) return "\u001b[Z"
    if (key === Qt.Key_Left) return terminalCsi("D", event)
    if (key === Qt.Key_Right) return terminalCsi("C", event)
    if (key === Qt.Key_Up) return terminalCsi("A", event)
    if (key === Qt.Key_Down) return terminalCsi("B", event)
    if (key === Qt.Key_Home) return terminalCsi("H", event)
    if (key === Qt.Key_End) return terminalCsi("F", event)
    if (key === Qt.Key_PageUp) return terminalCsi("~", event, 5)
    if (key === Qt.Key_PageDown) return terminalCsi("~", event, 6)
    if (key === Qt.Key_F1) return "\u001bOP"; if (key === Qt.Key_F2) return "\u001bOQ"; if (key === Qt.Key_F3) return "\u001bOR"; if (key === Qt.Key_F4) return "\u001bOS"
    if (key === Qt.Key_F5) return terminalCsi("~", event, 15); if (key === Qt.Key_F6) return terminalCsi("~", event, 17); if (key === Qt.Key_F7) return terminalCsi("~", event, 18); if (key === Qt.Key_F8) return terminalCsi("~", event, 19)
    if (key === Qt.Key_F9) return terminalCsi("~", event, 20); if (key === Qt.Key_F10) return terminalCsi("~", event, 21); if (key === Qt.Key_F11) return terminalCsi("~", event, 23); if (key === Qt.Key_F12) return terminalCsi("~", event, 24)
    if (ctrl && key === Qt.Key_Space) return prefix + "\x00"
    if (ctrl && key >= Qt.Key_A && key <= Qt.Key_Z) {
      var letter = String.fromCharCode(key + 32)
      var controlCode = String.fromCharCode(letter.charCodeAt(0) - 96)
      return prefix + controlCode
    }
    if (ctrl && key === Qt.Key_Backspace) return alt ? "\u001b\x17" : "\x17"
    if (ctrl && key === Qt.Key_Left) return terminalCsi("D", event)
    if (ctrl && key === Qt.Key_Right) return terminalCsi("C", event)
    if (ctrl && key === Qt.Key_Up) return terminalCsi("A", event)
    if (ctrl && key === Qt.Key_Down) return terminalCsi("B", event)
    if (alt && event.text && event.text.length > 0) return "\u001b" + event.text
    if (key === Qt.Key_Space) return prefix + " "
    return prefix + (event.text || "")
  }

  function openLauncher(query) {
    var q = typeof query === "string" ? query : ""
    if (root.terminalOpen) root.closeTerminal()
    if (root.settingsMenuOpen) root.closeSettingsMenu()
    if (root.trayMenuOpen) root.closeTrayMenu()
    root.endTakeover()
    root.peek = false
    peekTimer.stop()
    leaveTimer.stop()
    root.tipItem = null
    root.tipText = ""
    tipTimer.stop()
    root.launcherOpen = true
    root.launcherQuery = q
    // Keep the regular app/file launcher as the default; Omarchy's full
    // menu opens from its dedicated result inside this same surface.
    root.launcherMenuView = false
    root.launcherMenuMode = "menu"
    root.launcherMenuActive = "root"
    root.launcherMenuStack = []
    if (launcherInput) launcherInput.text = q
    root.launcherIndex = 0
    root.launcherFileResults = []
    root.launcherSearching = false
    if (!root.launcherMenuLanguageLoaded && !launcherMenuLanguageProc.running)
      launcherMenuLanguageProc.running = true
    if (root.launcherMenuLoaded) root.evaluateLauncherMenuGuards()
    root.stopLauncherFileSearch()
    launcherFileDebounce.stop()
    if (!root.launcherMenuView && q.trim().length >= 2) launcherFileDebounce.restart()
    Qt.callLater(function() {
      if (!root.launcherOpen || !launcherInput) return
      if (launcherInput.text !== root.launcherQuery) launcherInput.text = root.launcherQuery
      launcherInput.forceActiveFocus()
      launcherInput.cursorPosition = launcherInput.length
    })
  }

  function closeLauncher() {
    if (!root.launcherOpen) return
    root.launcherOpen = false
    root.launcherQuery = ""
    root.launcherMenuView = false
    root.launcherMenuMode = "menu"
    root.launcherMenuActive = "root"
    root.launcherMenuStack = []
    root.launcherMenuAltHeld = false
    if (launcherInput) launcherInput.text = ""
    root.launcherIndex = 0
    root.launcherFileResults = []
    root.launcherSearching = false
    launcherFileDebounce.stop()
    root.stopLauncherFileSearch()
  }

  function toggleLauncher() {
    if (root.launcherOpen) root.closeLauncher()
    else root.openLauncher("")
  }

  function setLauncherQuery(value) {
    var q = String(value || "")
    if (root.launcherQuery === q) return
    root.launcherQuery = q
    // TextInput owns its text while the user types, so mirror programmatic
    // changes (the clear button) back into it explicitly.
    if (launcherInput && launcherInput.text !== q) launcherInput.text = q
    root.launcherIndex = 0
    root.launcherFileResults = []
    root.launcherSearching = false
    root.stopLauncherFileSearch()
    launcherFileDebounce.stop()
    if (root.launcherOpen && !root.launcherMenuView && q.trim().length >= 2)
      launcherFileDebounce.restart()
    if (root.launcherOpen && root.launcherMenuGuardsReady)
      root.loadLauncherMenuProvidersForSearch(q)
  }

  function moveLauncher(delta) {
    var count = root.launcherResults.length
    if (count === 0) return
    var step = delta < 0 ? -1 : 1
    var remaining = Math.abs(delta)
    var next = root.launcherIndex
    while (remaining > 0) {
      var attempts = 0
      do {
        next = (next + step + count) % count
        attempts++
      } while (attempts < count && root.launcherResults[next].disabled)
      if (!root.launcherResults[next].disabled) remaining--
      else break
    }
    root.launcherIndex = next
    if (launcherList) launcherList.positionViewAtIndex(next, ListView.Contain)
  }

  function activateLauncher() {
    if (root.launcherIndex < 0 || root.launcherIndex >= root.launcherResults.length) return
    root.activateLauncherResult(root.launcherResults[root.launcherIndex])
  }

  function activateLauncherResult(result) {
    if (!result) return
    if (result.kind === "app") {
      root.closeLauncher()
      root.launchDesktopEntry(result.entry)
      return
    }
    if (result.kind === "file" || result.kind === "folder") {
      var path = String(result.path || "")
      root.closeLauncher()
      if (path !== "") Quickshell.execDetached(["xdg-open", path])
      return
    }
    if (result.kind === "command") {
      var argv = LauncherModel.commandArgv(result.command)
      root.closeLauncher()
      if (argv.length > 0) Quickshell.execDetached(argv)
      return
    }
    if (result.kind === "menu-root") {
      root.enterLauncherMenu("root", false)
      return
    }
    if (result.kind === "menu-keybinding") {
      var binding = result.keybinding
      root.closeLauncher()
      if (binding && binding.dispatcher)
        Quickshell.execDetached(["omarchy-menu-keybindings", "--dispatch",
          binding.dispatcher, binding.arg])
      return
    }
    if (result.kind === "menu-entry" || result.kind === "menu-row" || result.kind === "menu-app") {
      root.activateLauncherMenuEntry(result.menuEntry || root.launcherMenuItemsById[result.menuId])
      return
    }
    if (result.kind === "menu-back") {
      root.backLauncherMenu()
      return
    }
    if (result.kind === "menu-info") return
    var url = String(result.url || "")
    root.closeLauncher()
    if (url !== "") Quickshell.execDetached(["omarchy", "launch", "browser", url])
  }

  function launchDesktopEntry(entry) {
    if (!entry) return
    var id = String(entry.id || "")
    if (id === "") return
    var appLibrary = root.shell ? root.shell.appLibrary : null
    if (appLibrary && typeof appLibrary.launch === "function") {
      appLibrary.launch(id, String(entry.name || id))
      return
    }
    var command = []
    try {
      command = (entry.command || []).filter(function(word) { return !/^%[a-zA-Z]$/.test(String(word)) })
    } catch (e) { command = [] }
    if (entry.runInTerminal && command.length > 0) {
      Quickshell.execDetached(["omarchy-launch-tui"].concat(command))
      return
    }
    // The model's id omits the .desktop suffix; gtk-launch needs it back.
    Quickshell.execDetached(["uwsm-app", "--", "gtk-launch", "--", id + ".desktop"])
  }

  // A killed search still delivers its (empty) output, so every search owns a
  // fresh Process carrying the serial it was started for. Late output from an
  // older search then fails the serial check instead of clearing newer hits.
  function stopLauncherFileSearch() {
    root.launcherSearchSerial++
    if (launcherSearchProc) {
      launcherSearchProc.destroy()
      launcherSearchProc = null
    }
  }

  function startLauncherFileSearch() {
    if (!root.launcherOpen) return
    var query = root.launcherQuery.trim()
    root.stopLauncherFileSearch()
    if (query.length < 2) {
      root.launcherFileResults = []
      root.launcherSearching = false
      return
    }
    var serial = root.launcherSearchSerial
    var proc = launcherSearchComponent.createObject(root, {
      serial: serial,
      command: [root.searchScript, query]
    })
    if (!proc) {
      root.launcherSearching = false
      return
    }
    launcherSearchProc = proc
    proc.running = true
    root.launcherSearching = true
  }

  function acceptLauncherFiles(raw, serial) {
    if (serial !== root.launcherSearchSerial || !root.launcherOpen) return
    root.launcherFileResults = LauncherModel.parseFileRows(raw, root.homeDir)
    root.launcherSearching = false
    if (root.launcherIndex >= root.launcherResults.length)
      root.launcherIndex = Math.max(0, root.launcherResults.length - 1)
  }

  function acceptLauncherMenu(raw, extension) {
    var previous = extension ? root.launcherMenuExtensionItems : root.launcherMenuBaseItems
    var parsed = OmarchyMenuModel.keepMenuRows(previous, raw, !extension)
    if (extension) root.launcherMenuExtensionItems = parsed
    else root.launcherMenuBaseItems = parsed
    if (extension) root.launcherMenuExtensionLoaded = true
    else root.launcherMenuBaseLoaded = true
    root.rebuildLauncherMenuModel()
  }

  function rebuildLauncherMenuModel() {
    var translated = OmarchyMenuModel.applyTranslations(
      root.launcherMenuBaseItems, root.launcherMenuCatalog)
    var rootCatalog = root.launcherMenuCatalog.root || ({})
    var merged = OmarchyMenuModel.mergeMenuSources(translated,
      root.launcherMenuExtensionItems, rootCatalog.label || "Go")
    root.launcherMenuItemsById = merged.items
    root.launcherMenuItemOrder = merged.itemOrder
    root.launcherMenuLoaded = root.launcherMenuBaseLoaded
      && root.launcherMenuExtensionLoaded && root.launcherMenuCatalogLoaded
    if (root.launcherMenuLoaded) root.evaluateLauncherMenuGuards()
  }

  function acceptLauncherMenuLanguage(raw) {
    root.launcherMenuLanguage = String(raw || "").trim() || "en"
    if (!/^[a-z]{2,3}(-[A-Za-z]{2})?$/.test(root.launcherMenuLanguage))
      root.launcherMenuLanguage = "en"
    root.launcherMenuLanguageLoaded = true
    launcherMenuCatalogProc.command = ["bash", "-lc",
      "if [ -r \"$1\" ]; then cat -- \"$1\"; fi",
      "island-menu-catalog",
      (Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy")
        + "/default/i18n/" + root.launcherMenuLanguage + "/menu.json"]
    launcherMenuCatalogProc.running = true
  }

  function acceptLauncherMenuCatalog(raw) {
    try {
      root.launcherMenuCatalog = JSON.parse(String(raw || "")) || ({})
    } catch (e) {
      root.launcherMenuCatalog = ({})
    }
    root.launcherMenuCatalogLoaded = true
    root.rebuildLauncherMenuModel()
  }

  Component {
    id: launcherSearchComponent
    Process {
      id: searchProc
      property int serial: 0
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: root.acceptLauncherFiles(text, searchProc.serial)
      }
      onExited: function(code) {
        if (searchProc.serial === root.launcherSearchSerial)
          root.launcherSearching = false
      }
    }
  }
  Timer { id: launcherFileDebounce; interval: 220; onTriggered: root.startLauncherFileSearch() }
  Process {
    id: launcherCommandsProc
    command: ["omarchy", "commands", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = null
        try { parsed = JSON.parse(text) } catch (e) { parsed = null }
        root.launcherCommands = parsed && parsed.ok && Array.isArray(parsed.commands) ? parsed.commands : []
        root.launcherCommandsLoaded = true
      }
    }
    onExited: function(code) {
      if (code !== 0) root.launcherCommandsLoaded = true
    }
  }
  FileView {
    id: launcherMenuFile
    path: (Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy")
      + "/default/omarchy/omarchy-menu.jsonc"
    watchChanges: true
    printErrors: false
    onLoaded: root.acceptLauncherMenu(text(), false)
    onLoadFailed: {
      if (!root.launcherMenuBaseLoaded) root.acceptLauncherMenu("", false)
    }
  }
  FileView {
    id: launcherMenuExtensionFile
    path: root.homeDir + "/.config/omarchy/extensions/omarchy-menu.jsonc"
    watchChanges: true
    printErrors: false
    onLoaded: root.acceptLauncherMenu(text(), true)
    onLoadFailed: {
      if (!root.launcherMenuExtensionLoaded) root.acceptLauncherMenu("", true)
    }
  }
  Process {
    id: launcherMenuLanguageProc
    readonly property string languagePath: Quickshell.env("OMARCHY_LANGUAGE_FILE")
      || ((Quickshell.env("XDG_CONFIG_HOME") || (root.homeDir + "/.config")) + "/omarchy/language")
    command: ["bash", "-lc", "if [ -r \"$1\" ]; then cat -- \"$1\"; fi",
      "island-menu-language", languagePath]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.acceptLauncherMenuLanguage(text)
    }
  }
  Process {
    id: launcherMenuCatalogProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.acceptLauncherMenuCatalog(text)
    }
  }
  Process {
    id: launcherKeybindingsProc
    command: ["omarchy-menu-keybindings", "--records"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = OmarchyMenuModel.parseKeybindingsRecords(text)
        root.launcherKeybindings = parsed.entries
        root.launcherKeybindingsLoaded = true
      }
    }
    onExited: function(code) {
      if (code !== 0) root.launcherKeybindingsLoaded = true
    }
  }
  Process {
    id: launcherMenuGuardProc
    property string collected: ""
    stdout: SplitParser {
      onRead: function(data) { launcherMenuGuardProc.collected += data + "\n" }
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0 || exitStatus !== 0) {
        if (root.launcherMenuGuardsPending) Qt.callLater(function() { root.evaluateLauncherMenuGuards() })
        else root.launcherMenuGuardsReady = true
        return
      }
      var nextWhen = ({})
      var nextChecked = ({})
      var nextDisabled = ({})
      var lines = launcherMenuGuardProc.collected.split("\n")
      for (var i = 0; i < lines.length; i++) {
        var line = lines[i].trim()
        if (!line) continue
        var colon = line.lastIndexOf(":")
        if (colon < 0) continue
        var value = line.substring(colon + 1) === "1"
        var rest = line.substring(0, colon)
        var tagAt = rest.lastIndexOf(":")
        if (tagAt < 0) continue
        var id = rest.substring(0, tagAt)
        var tag = rest.substring(tagAt + 1)
        if (tag === "w") nextWhen[id] = value
        else if (tag === "c") nextChecked[id] = value
        else if (tag === "d") nextDisabled[id] = value
      }
      root.launcherMenuWhen = nextWhen
      root.launcherMenuChecked = nextChecked
      root.launcherMenuDisabled = nextDisabled
      root.launcherMenuGuardsReady = true
      if (root.launcherQuery.trim()) root.loadLauncherMenuProvidersForSearch(root.launcherQuery)
      if (root.launcherMenuGuardsPending) Qt.callLater(function() { root.evaluateLauncherMenuGuards() })
    }
  }
  Process {
    id: launcherMenuProviderProc
    property string collected: ""
    property string menuId: ""
    property string provider: ""
    stdout: SplitParser {
      onRead: function(data) { launcherMenuProviderProc.collected += data + "\n" }
    }
    onExited: {
      root.mergeLauncherMenuProviderRows(launcherMenuProviderProc.collected,
        launcherMenuProviderProc.menuId, launcherMenuProviderProc.provider)
      if (root.launcherMenuProviderQueue.length > 0) {
        var queue = root.launcherMenuProviderQueue.slice()
        var nextId = queue.shift()
        root.launcherMenuProviderQueue = queue
        Qt.callLater(function() { root.loadLauncherMenuProvider(nextId) })
      }
    }
  }
  Connections {
    target: root.shell ? root.shell.appLibrary : null
    function onAppsChanged() {
      if (root.launcherMenuProvidersLoaded.apps)
        root.loadLauncherMenuProvider("apps")
    }
  }

  // ---- Panel controls: chevrons that open the bar's own panels. A chevron is
  //      offered only when its widget is actually on the bar.
  property var barWidgetIds: ({})
  function sameWidget(left, right) {
    if (left === right) return true
    var short = String(right).split(".").pop()
    return left.indexOf("." + short) === left.length - short.length - 1
  }
  function hasBarEntry(id) {
    for (var key in barWidgetIds) if (sameWidget(key, id)) return true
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
  readonly property var footerPanels: panelCatalog.filter(function(c) {
    return c.id !== "omarchy.network" && c.id !== "omarchy.bluetooth"
      && c.id !== "omarchy.audio" && c.id !== "omarchy.monitor"
      && c.id !== "omarchy.agents" && hasBarEntry(c.id)
  })

  // ---- Extra bar widgets: anything else living on the bar gets a chip here,
  //      including third-party plugins. Stock widgets the Island already
  //      covers (clock, workspaces, tray, sliders and the six panels above)
  //      stay out so the row does not repeat them.
  property var barWidgets: []
  readonly property var nativeBarWidgets: [
    "omarchy.clock", "omarchy.workspaces", "omarchy.menu", "omarchy.tray",
    "omarchy.indicators", "omarchy.spacer", "omarchy.active-window",
    "omarchy.microphone", "omarchy.network", "omarchy.bluetooth",
    "omarchy.audio", "omarchy.agents", "omarchy.power", "omarchy.monitor",
    "omarchy.weather", "omarchy.elsewhen", "crmne.lyrics"
  ]
  readonly property var barWidgetGlyphs: ({
    "omarchy.weather": "󰖐",
    "omarchy.elsewhen": "󰥔",
    "omarchy.mv7plus": "󰍬",
    "omarchy.system-update": "󰚰",
    "omarchy.keyboard-layout": "󰌌",
    "kushal.pomodoro": "󰔛",
    "devinblack001.sysinfo": "󰍛",
    "crmne.lyrics": "\u{F0370}",
    "lutfi.glass": "󰾆",
    "kushal.nightlight-schedule": "󰔎"
  })
  function isNativeBarWidget(id) {
    for (var i = 0; i < nativeBarWidgets.length; i++)
      if (sameWidget(String(id), nativeBarWidgets[i])) return true
    return false
  }
  function barWidgetGlyph(id, name) {
    for (var key in barWidgetGlyphs)
      if (sameWidget(String(id), key)) return barWidgetGlyphs[key]
    var stem = String(name || id).replace(/^omarchy\./, "")
    var match = stem.match(/[A-Za-z0-9]/)
    return match ? match[0].toUpperCase() : "󰐱"
  }
  function hasAccessibleBarWidget(id) {
    if (hasBarEntry(id)) return true
    for (var i = 0; i < barWidgets.length; i++)
      if (barWidgets[i].id === id) return true
    return false
  }
  Process {
    id: barWidgetsProc
    command: [root.barWidgetScript, "list"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyBarWidgets(text)
    }
  }
  property int barWidgetTries: 0
  // The shell may still be coming up at login, so probe a few times; later
  // refreshes come from shell.json changes.
  Timer {
    interval: 1500
    running: root.barWidgetTries < 3
    repeat: true
    onTriggered: { root.barWidgetTries++; root.refreshBarWidgets() }
  }
  function refreshBarWidgets() {
    if (!barWidgetsProc.running) barWidgetsProc.running = true
  }
  function applyBarWidgets(raw) {
    var list = null
    try { list = JSON.parse(raw) } catch (e) { list = null }
    if (!Array.isArray(list) || list.length === 0) return
    var ids = {}
    var out = []
    for (var i = 0; i < list.length; i++) {
      var w = list[i]
      if (!w || typeof w.id !== "string" || w.id === "") continue
      ids[w.id] = true
      if (w.interactive !== true) continue
      if (isNativeBarWidget(w.id)) continue
      var label = String(w.name || w.id)
      out.push({ id: w.id, label: label, category: String(w.category || ""), glyph: barWidgetGlyph(w.id, label) })
    }
    root.barWidgetIds = ids
    root.barWidgets = out
  }
  readonly property int barWidgetRowHeight: {
    if (barWidgets.length === 0) return 0
    var rows = Math.ceil(barWidgets.length / 12)
    return 6 + rows * 26 + (rows - 1) * 8
  }
  Timer { id: panelFold; interval: 600; onTriggered: root.hovered = false }
  onPanelOpenChanged: if (panelOpen && panelFold.running) { panelFold.stop(); hovered = false }
  // Weather, Elsewhen and Agents are drawn by the island now, so their bar
  // chips and footer buttons open the matching internal menu instead of the
  // stock panel.
  function menuForBarWidget(id) {
    if (sameWidget(String(id), "omarchy.weather")) return "weather"
    if (sameWidget(String(id), "omarchy.elsewhen")) return "clocks"
    if (sameWidget(String(id), "omarchy.agents")) return "agents"
    return ""
  }
  function openPanel(id) {
    var menu = menuForBarWidget(id)
    if (menu !== "") { toggleSettingsMenu(menu); return }
    if (!hasAccessibleBarWidget(id)) return
    panelFold.restart()
    Quickshell.execDetached([root.barWidgetScript, "open", String(id)])
  }
  function toggleSettingsMenu(section) {
    if (root.menuSections.indexOf(section) < 0) return
    if (terminalOpen) closeTerminal()
    if (trayMenuOpen) closeTrayMenu()
    if (menuSwitching) {
      pendingLyricsPage = false
      pendingSettingsFocus = section
      if (launcherOpen) closeLauncher()
      settingsMenuSwitchTimer.restart()
      return
    }
    if (settingsMenuOpen && settingsFocus === section && !launcherOpen) {
      settingsMenuOpen = false
      settingsContextOpen = false
      if (wifiPromptOpen) closeWifiPrompt()
      return
    }
    if (launcherOpen || settingsMenuOpen || (expanded && page === lyricsPage)) {
      pendingLyricsPage = false
      pendingSettingsFocus = section
      settingsContextOpen = false
      if (wifiPromptOpen) closeWifiPrompt()
      menuSwitching = true
      leaveTimer.stop()
      peekTimer.stop()
      if (launcherOpen) closeLauncher()
      settingsMenuOpen = false
      hovered = false
      peek = false
      forcedOpen = false
      page = 0
      settingsMenuSwitchTimer.restart()
      return
    }
    settingsFocus = section
    settingsContextOpen = false
    settingsMenuOpen = true
    endTakeover()
    peek = false
    peekTimer.stop()
    leaveTimer.stop()
  }
  function closeSettingsMenu() {
    settingsMenuSwitchTimer.stop()
    menuSwitching = false
    settingsMenuOpen = false
    settingsContextOpen = false
    if (wifiPromptOpen) closeWifiPrompt()
  }
  function openLyricsPage() {
    if (!lyricsEnabled) return "disabled"
    if (terminalOpen) closeTerminal()
    if (trayMenuOpen) closeTrayMenu()
    endTakeover()
    if (settingsMenuOpen || menuSwitching) {
      pendingLyricsPage = true
      settingsContextOpen = false
      if (wifiPromptOpen) closeWifiPrompt()
      settingsMenuOpen = false
      menuSwitching = true
      leaveTimer.stop()
      hovered = false
      peek = false
      forcedOpen = false
      settingsMenuSwitchTimer.restart()
    } else {
      page = lyricsPage
      forcedOpen = true
      peek = false
      peekTimer.stop()
      leaveTimer.stop()
    }
    return "ok"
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
    wifiVerifyProc.handled = true
    if (wifiVerifyProc.running) wifiVerifyProc.running = false
    if (wifiConnectProc.running) wifiConnectProc.running = false
    Qt.callLater(function() { if (root.settingsMenuOpen && keyCatcher) keyCatcher.forceActiveFocus() })
  }
  function wifiConnectSucceeded() {
    if (!wifiPromptOpen) return
    wifiPromptBusy = false
    wifiPromptOpen = false
    wifiPromptPassword = ""
    wifiPromptIdentity = ""
    wifiPromptError = ""
    menuTick++
    Qt.callLater(function() { if (settingsMenuOpen && keyCatcher) keyCatcher.forceActiveFocus() })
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
    if (!settingsMenuOpen || settingsFocus !== kind) {
      settingsFocus = kind
      settingsMenuOpen = true
    }
    settingsContextKind = kind
    settingsContextRow = row
    settingsContextX = x
    settingsContextY = y
    settingsContextOpen = true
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
  onSettingsMenuOpenChanged: {
    syncWifiScanner()
    if (!settingsMenuOpen) {
      closeSettingsContext()
      if (wifiPromptOpen) closeWifiPrompt()
    }
    if (settingsMenuOpen) {
      if (settingsFocus === "weather") refreshWeather(true)
      else if (settingsFocus === "agents") refreshAgents()
      Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
    }
  }

  // ---- System tray: the same StatusNotifierItems the bar's tray reads.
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
    var openers = trayMenuStack
    trayMenuStack = []
    for (var i = openers.length - 1; i >= 0; i--) openers[i].opener.destroy()
  }
  function openTrayMenu(item) {
    if (!item) return
    if (!item.hasMenu) {
      Quickshell.execDetached(["omarchy-tray-context-menu", String(item.id || "")])
      return
    }
    if (!item.menu) return
    if (terminalOpen) closeTerminal()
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
  onTrayMenuOpenChanged: if (trayMenuOpen) Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
  onTrayItemsChanged: if (trayMenuOwner && trayItems.indexOf(trayMenuOwner) === -1) closeTrayMenu()
  // ---- Native controls: the same services the bar's own panels use.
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
    for (var i = 0; i < nets.length; i++) if (nets[i] && nets[i].connected) return nets[i]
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

  // ---- Hidden menus: plain rows rather than live service objects, so a scan
  //      that removes a network cannot leave a delegate holding a wrapper.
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
    if (!row.known && row.secured) { root.openWifiPrompt(row); return }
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
  function bluetoothKnown(dev) { return !!(dev && (dev.paired || dev.bonded || dev.trusted)) }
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
    : settingsFocus === "bluetooth" ? strings.t("bluetooth.title")
    : settingsFocus === "weather" ? strings.t("weather.title")
    : settingsFocus === "clocks" ? strings.t("clocks.title")
    : settingsFocus === "agents" ? strings.t("agents.title")
    : strings.t("battery.title")
  readonly property string settingsGlyph: settingsFocus === "wifi"
      ? (root.connectedWifi ? "󰤨" : (Networking.wifiEnabled ? "󰤭" : "󰤮"))
    : settingsFocus === "bluetooth"
      ? (root.btAdapter && root.btAdapter.enabled ? (root.btConnectedName !== "" ? "󰂱" : "󰂯") : "󰂲")
    : settingsFocus === "weather"
      ? (root.weatherReport ? root.weatherReport.glyph : "󰖐")
    : settingsFocus === "clocks" ? "󰥔"
    : settingsFocus === "agents" ? "󱚣"
    : root.batteryGlyph
  readonly property string settingsStatus: settingsFocus === "wifi" ? root.wifiLabel
    : settingsFocus === "bluetooth" ? root.btLabel
    : settingsFocus === "weather" ? root.weatherMenuStatus
    : settingsFocus === "clocks" ? root.clocksMenuStatus
    : settingsFocus === "agents" ? root.agentsMenuStatus
    : root.batteryStateLabel + (root.batteryInfo.rate ? " · " + root.batteryReading("rate") : "")

  // ---- Battery: live UPower state, readings and the persisted 24-hour tally.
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

  // ---- Charger arrival: a green fill, a popping bolt and a light sweep.
  readonly property bool acOnline: !UPower.onBattery
  property bool powerReady: false
  property bool lastAcOnline: false
  property real chargeFill: 0
  property real chargePop: 1
  property real chargeSheen: 0
  Timer {
    interval: 2000; running: true
    onTriggered: { root.lastAcOnline = root.acOnline; root.powerReady = true }
  }
  NumberAnimation {
    id: chargeFillAnim
    target: root; property: "chargeFill"
    from: 0; to: root.batteryFraction
    duration: 900; easing.type: Easing.OutCubic
  }
  NumberAnimation {
    id: chargePopAnim
    target: root; property: "chargePop"
    from: 0.4; to: 1
    duration: 480; easing.type: Easing.OutBack
  }
  SequentialAnimation {
    id: chargeSheenAnim
    loops: 2
    NumberAnimation {
      target: root; property: "chargeSheen"
      from: 0; to: 1; duration: 750; easing.type: Easing.InOutQuad
    }
    PauseAnimation { duration: 180 }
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
      } catch (e) { /* keep the last valid history while the file is replaced */ }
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
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.powerProfiles = BatteryModel.parseProfiles(text) }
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

  // ---- Geometry. A floating capsule that grows downward when it has news.
  readonly property real compactW: (hasMedia ? 222 : 132) + activeCount * 20 + (terminalBackgroundAlive && !terminalOpen ? 22 : 0)
  readonly property real compactH: 32
  readonly property real topGap: 4
  readonly property real maxCardW: 460
  readonly property real maxCardH: 246

  // ---- Auto-hide: tuck into the edge unless there is something to show.
  readonly property bool autoHide: !(settings && settings.autoHide === false)
  readonly property real tuckedPeek: 3
  readonly property real hoverMargin: 24
  readonly property bool desktopEmpty: {
    var ws = Hyprland.focusedWorkspace
    return !(ws && ws.toplevels && ws.toplevels.values.length > 0)
  }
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
      for (var k = 0; k < barWidgets.length; k++)
        if (sameWidget(id, barWidgets[k].id)) return true
    }
    return false
  }
  // Background terminal work keeps the island in view, like playback does:
  // the compact terminal glyph is the only sign the session is still running.
  readonly property bool tucked: autoHide && !menuSwitching && !desktopEmpty
    && takeover === "" && !expanded && !panelOpen && !terminalBackgroundRunning
  function peekPop(ms) {
    peek = true
    peekTimer.interval = Math.max(1000, ms || 3000)
    peekTimer.restart()
  }
  onPlayingChanged: if (playing && hasMedia) peekPop(3000)

  // New screenshots: watch the directory instead of polling `ls` every 3s.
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
  FileView {
    path: root.screenshotDir + "/"
    watchChanges: true
    printErrors: false
    onFileChanged: if (!shotProc.running) shotProc.running = true
  }

  readonly property real targetW: {
    if (menuSwitching) return compactW
    if (terminalOpen) return terminalWidth
    if (launcherOpen) return launcherWidth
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
    if (menuSwitching) return compactH
    if (terminalOpen) return terminalHeight
    if (launcherOpen) return launcherHeight
    if (trayMenuOpen) {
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
      : (page === 1 ? ((root.source !== null ? 168 : 140) + (root.trayRowVisible ? 36 : 0) + root.barWidgetRowHeight)
      : (page === 2 ? 184 : maxCardH))
    return compactH
  }

  QsMenuOpener { id: trayMenuOpener; menu: root.trayMenuOwner ? root.trayMenuOwner.menu : null }

  // A tray icon, recolouring symbolic art with the island foreground.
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

  // ---- Shared UI primitives. Inline components keep the card markup small
  //      without changing how it looks or behaves.
  component T: Text {
    textFormat: Text.PlainText
    font.family: Style.font.family
    color: root.dim
    font.pixelSize: 12
  }
  component G: Text {
    textFormat: Text.PlainText
    font.family: Style.font.family
    color: root.fg
    font.pixelSize: 13
  }
  component IconBtn: Rectangle {
    id: btn
    property string glyph: ""
    property string tip: ""
    property color ink: root.fg
    property int box: 24
    signal hit()
    width: box; height: box; radius: box / 2
    color: area.containsMouse || area.pressed ? root.chip : "transparent"
    G { anchors.centerIn: parent; text: btn.glyph; color: btn.ink; font.pixelSize: Math.round(btn.box * 0.55) }
    MouseArea {
      id: area
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (btn.tip) root.showTip(btn.tip, btn)
      onExited: if (btn.tip) root.hideTip(btn)
      onClicked: btn.hit()
    }
  }
  component RoundChip: Rectangle {
    id: chipItem
    property string glyph: ""
    property string tip: ""
    property color ink: root.fg
    property bool active: false
    property color activeFill: root.chip
    property int box: 24
    property int glyphSize: Math.round(box * 0.55)
    signal hit()
    width: box; height: box; radius: box / 2
    color: active ? activeFill : (area.containsMouse ? root.chip : "transparent")
    scale: area.pressed ? 0.92 : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(80) } }
    G { anchors.centerIn: parent; text: chipItem.glyph; color: chipItem.ink; font.pixelSize: chipItem.glyphSize }
    MouseArea {
      id: area
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (chipItem.tip) root.showTip(chipItem.tip, chipItem)
      onExited: if (chipItem.tip) root.hideTip(chipItem)
      onClicked: chipItem.hit()
    }
  }
  component SliderRow: Item {
    id: sliderRow
    property string glyph: ""
    property string label: ""
    property real value: 0
    property string readout: ""
    property bool dimmed: false
    property string tip: ""
    property bool chevron: false
    property string panelId: ""
    property bool live: true
    property real stepSize: 0.05
    signal moved(real v)
    signal released(real v)
    signal mute()
    width: parent ? parent.width : 0
    height: 30
    G {
      x: 0; width: 22
      anchors.verticalCenter: parent.verticalCenter
      text: sliderRow.glyph
      color: sliderRow.dimmed ? root.dim : root.fg
      font.pixelSize: 15
      MouseArea { anchors.fill: parent; onClicked: sliderRow.mute() }
    }
    T { x: 30; width: 108; anchors.verticalCenter: parent.verticalCenter; text: sliderRow.label; elide: Text.ElideRight; color: root.fg }
    Ui.PanelSlider {
      x: 152; width: sliderRow.width - 220
      anchors.verticalCenter: parent.verticalCenter
      value: Math.max(0, sliderRow.value)
      step: sliderRow.stepSize
      fillColor: root.fg; knobColor: root.fg; trackColor: root.chip
      onMoved: function(v) { if (sliderRow.live) sliderRow.moved(v) }
      onReleased: function(v) { if (!sliderRow.live) sliderRow.released(v) }
      onRightClicked: sliderRow.mute()
    }
    T {
      width: 40; horizontalAlignment: Text.AlignRight
      anchors { right: parent.right; rightMargin: 30; verticalCenter: parent.verticalCenter }
      text: sliderRow.readout
      color: sliderRow.dimmed ? root.dim : root.fg
    }
    IconBtn {
      visible: sliderRow.chevron
      box: 24
      anchors { right: parent.right; verticalCenter: parent.verticalCenter }
      glyph: "󰅂"
      tip: sliderRow.tip
      onHit: root.openPanel(sliderRow.panelId)
    }
  }
  component MenuRow: Rectangle {
    id: menuRow
    required property var rowData
    property string glyph: ""
    property string name: ""
    property string detail: ""
    property bool connected: false
    signal activated()
    signal menu()
    width: parent ? parent.width : 0
    height: 25
    radius: 6
    color: rowMouse.containsMouse ? root.chip
      : (menuRow.connected ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06) : "transparent")
    G { x: 6; width: 18; anchors.verticalCenter: parent.verticalCenter; text: menuRow.glyph; color: menuRow.connected ? root.fg : root.dim }
    T {
      x: 30; width: menuRow.width - 128
      anchors.verticalCenter: parent.verticalCenter
      text: menuRow.name; elide: Text.ElideRight
      color: menuRow.connected ? root.fg : root.dim
      font.pixelSize: 11
    }
    T {
      anchors { right: parent.right; rightMargin: 28; verticalCenter: parent.verticalCenter }
      text: menuRow.detail
      font.pixelSize: 9
    }
    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: function(mouse) { if (mouse.button === Qt.RightButton) menuRow.menu(); else menuRow.activated() }
    }
    IconBtn {
      box: 20
      anchors { right: parent.right; rightMargin: 2; verticalCenter: parent.verticalCenter }
      glyph: "⋯"
      ink: root.dim
      onHit: menuRow.menu()
    }
  }
  PanelWindow {
    id: win
    screen: Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
    anchors { top: true }
    margins.top: 0
    implicitWidth: 720
    implicitHeight: 520
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "maestro-island"
    // A terminal summoned by shortcut must take the keyboard immediately. The
    // surface is always mapped, so Hyprland only grants focus for Exclusive;
    // switching to OnDemand after the prime drops it again.
    WlrLayershell.keyboardFocus: (root.settingsMenuOpen || root.trayMenuOpen || root.wifiPromptOpen || root.launcherOpen || root.terminalOpen) ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    mask: Region { item: hitZone }

    // Escape returns from a menu to the card, or folds the card.
    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: (root.settingsMenuOpen || root.trayMenuOpen) && !root.wifiPromptOpen
      Keys.onEscapePressed: {
        if (root.terminalOpen) root.terminalSend({ type: "escape" })
        else if (root.wifiPromptOpen) root.closeWifiPrompt()
        else if (root.trayMenuOpen) {
          if (root.trayMenuDepth > 0) root.leaveTraySubmenu()
          else root.closeTrayMenu()
        } else if (root.settingsContextOpen) root.closeSettingsContext()
        else root.closeSettingsMenu()
      }
    }

    Item {
      id: hitZone
      // Not hovered: the pill plus the sliver above it. Hovered: one fixed
      // rectangle the tallest card fits in, so the cursor cannot outrun it.
      readonly property bool wide: root.hovered || root.settingsMenuOpen || root.trayMenuOpen || root.forcedOpen || root.launcherOpen || root.terminalOpen
      readonly property real spanW: root.terminalOpen ? root.terminalWidth : (root.launcherOpen ? root.launcherWidth : root.maxCardW)
      readonly property real spanH: root.terminalOpen ? root.terminalHeight : (root.launcherOpen ? root.launcherHeight : root.maxCardH)
      x: wide ? (parent.width - spanW) / 2 - root.hoverMargin : pill.x
      y: 0
      width: wide ? spanW + 2 * root.hoverMargin : pill.width
      height: wide ? root.topGap + spanH + root.hoverMargin : pill.y + pill.height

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

    // Glow: a blurred copy of the pill's footprint, behind it. The blur layer
    // is disabled whenever there is nothing to glow with.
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
      Behavior on opacity { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: Style.duration(220) } }
      layer.enabled: opacity > 0.01
      layer.effect: MultiEffect { blurEnabled: true; blur: 1.0; blurMax: 28 }
    }

    Rectangle {
      id: pill
      anchors.horizontalCenter: parent.horizontalCenter
      y: root.tucked ? root.tuckedPeek - root.compactH : root.topGap
      color: root.surfaceColor
      clip: true
      width: root.targetW
      height: root.targetH
      radius: Math.min(root.targetH / 2, 28)

      Behavior on y      { NumberAnimation { duration: Style.duration(root.tucked ? 140 : 180); easing.type: Easing.OutCubic } }
      Behavior on width  { SpringAnimation { spring: 4.8; damping: 0.45; epsilon: 0.3 } }
      Behavior on height { SpringAnimation { spring: 4.8; damping: 0.45; epsilon: 0.3 } }
      Behavior on radius { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

      property real hAcc: 0
      property real vAcc: 0
      property bool swiped: false
      property bool dragged: false
      WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        orientation: Qt.Horizontal
        onWheel: function(event) {
          gestureEnd.restart()
          if (pill.swiped || root.takeover !== "" || root.settingsMenuOpen || root.trayMenuOpen || root.launcherOpen || root.terminalOpen) return
          pill.hAcc += event.angleDelta.x
          if (Math.abs(pill.hAcc) >= 60) {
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
          if ((event.modifiers & Qt.ShiftModifier) && dy !== 0 && !pill.swiped && !root.settingsMenuOpen && !root.trayMenuOpen && !root.launcherOpen && !root.terminalOpen) {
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
            if (root.settingsMenuOpen || root.trayMenuOpen || root.launcherOpen || root.terminalOpen) { pill.vAcc = 0; return }
            root.scrollVolume(pill.vAcc)
            pill.vAcc -= pill.vAcc > 0 ? 120 : -120
          }
        }
      }
      DragHandler {
        target: null
        acceptedButtons: Qt.LeftButton
        xAxis.enabled: true
        yAxis.enabled: false
        onTranslationChanged: {
          if (!active || pill.dragged || !root.expanded || root.takeover !== "" || root.settingsMenuOpen || root.trayMenuOpen || root.launcherOpen || root.terminalOpen
              || Math.abs(translation.x) < 40) return
          root.page = translation.x < 0 ? (root.page + 1) % root.pageCount
            : (root.page + root.pageCount - 1) % root.pageCount
          pill.dragged = true
        }
        onActiveChanged: if (!active) pill.dragged = false
      }
      Timer { id: gestureEnd; interval: 220; onTriggered: { pill.swiped = false; pill.hAcc = 0; pill.vAcc = 0 } }
      TapHandler {
        acceptedButtons: Qt.MiddleButton
        enabled: !root.terminalOpen
        onTapped: Quickshell.execDetached(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
      }

      // Seconds only while a card actually shows them; minutes when idle.
      SystemClock {
        id: clock
        // Seconds only for the big clock card; the compact clock on the media
        // card (and the idle pill) is fine on minute precision.
        precision: root.expanded && root.takeover === "" && root.page === 0 && !root.hasMedia
          ? SystemClock.Seconds : SystemClock.Minutes
      }
      readonly property font baseFont: Qt.font({ family: Style.font.family, pixelSize: 13, bold: true })

      Item {
        id: view
        anchors.fill: parent
        readonly property bool idle: root.takeover === "" && !root.expanded
        readonly property bool cardsHidden: root.settingsMenuOpen || root.trayMenuOpen || root.launcherOpen || root.terminalOpen
        readonly property bool card0: root.takeover === "" && root.expanded && !cardsHidden && root.page === 0
        readonly property bool card1: root.takeover === "" && root.expanded && !cardsHidden && root.page === 1
        readonly property bool card2: root.takeover === "" && root.expanded && !cardsHidden && root.page === 2
        readonly property bool card3: root.takeover === "" && root.expanded && !cardsHidden && root.page === 3

        // ---- Compact: clock, media and the always-on status glyphs.
        Row {
          anchors.centerIn: parent
          spacing: 10
          opacity: view.idle ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(100) } }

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
          T { text: Qt.formatTime(clock.date, "h:mm AP"); color: root.fg; font: pill.baseFont; anchors.verticalCenter: parent.verticalCenter }
          T {
            visible: root.hasMedia
            width: 90
            text: root.hasMedia ? root.player.trackTitle : ""
            elide: Text.ElideRight
            anchors.verticalCenter: parent.verticalCenter
          }
          Item {
            id: terminalBackgroundChip
            visible: root.terminalBackgroundAlive && !root.terminalOpen
            width: visible ? 18 : 0
            height: 18
            anchors.verticalCenter: parent.verticalCenter

            Rectangle {
              anchors.fill: parent
              radius: 6
              color: root.terminalBackgroundRunning ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16)
                : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06)
            }
            G {
              id: terminalBackgroundGlyph
              anchors.centerIn: parent
              text: "\ue795"
              color: root.terminalBackgroundRunning ? root.accent : root.dim
              opacity: root.terminalBackgroundRunning ? 1.0 : 0.55
              font.pixelSize: 14
              SequentialAnimation on opacity {
                running: root.terminalBackgroundRunning
                loops: Animation.Infinite
                NumberAnimation { to: 0.42; duration: 900; easing.type: Easing.InOutSine }
                NumberAnimation { to: 1.0; duration: 900; easing.type: Easing.InOutSine }
              }
            }
            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onEntered: root.showTip(strings.t("terminal.title") + (root.terminalBackgroundCommands.length > 0
                ? " · " + root.terminalBackgroundCommands.join(", ") : " · " + strings.t("terminal.backgroundRunning")), parent)
              onExited: root.hideTip(parent)
              onClicked: root.openTerminal()
            }
          }
          Repeater {
            model: root.privacyItems.filter(function(i) { return i.on })
            delegate: G {
              required property var modelData
              text: modelData.glyph
              color: modelData.tint
              anchors.verticalCenter: parent.verticalCenter
            }
          }
          Repeater {
            model: root.statusItems.filter(function(i) { return i.on })
            delegate: G {
              required property var modelData
              text: modelData.glyph
              color: modelData.urgent ? root.urgent : root.dim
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
          Behavior on opacity { NumberAnimation { duration: Style.duration(130) } }
          Rectangle {
            width: 36; height: 36; radius: 10; color: root.chip
            anchors.verticalCenter: parent.verticalCenter
            T {
              visible: root.notificationIconSource === ""
              anchors.centerIn: parent
              text: root.tAppName ? root.tAppName.charAt(0).toUpperCase() : "󰂚"
              color: root.fg; font.pixelSize: 16; font.bold: true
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
            T {
              width: parent.width
              text: root.tTitle; elide: Text.ElideRight
              color: root.fg; font.pixelSize: 14; font.bold: true
            }
            T {
              width: parent.width
              text: root.tBody; elide: Text.ElideRight
              font.pixelSize: 12
            }
            TapHandler { onTapped: root.invokeNotification(0) }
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
                T {
                  id: actionText
                  anchors.centerIn: parent
                  width: parent.width - 12
                  horizontalAlignment: Text.AlignHCenter
                  text: modelData.label
                  elide: Text.ElideRight
                  color: "#000000"; font.pixelSize: 10; font.bold: true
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
              T { anchors.centerIn: parent; text: strings.t("notifications.more"); color: root.fg; font.pixelSize: 10 }
              MouseArea {
                id: moreActionsArea
                anchors.fill: parent
                onClicked: root.openNotificationActions()
              }
            }
            IconBtn {
              glyph: "󰅖"
              ink: root.dim
              box: 28
              anchors.verticalCenter: parent.verticalCenter
              onHit: root.dismissNotification()
            }
          }
        }

        // ---- Volume / brightness takeover
        Row {
          anchors { fill: parent; leftMargin: 20; rightMargin: 20 }
          spacing: 12
          opacity: root.takeover === "volume" || root.takeover === "brightness" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
          G { width: 24; anchors.verticalCenter: parent.verticalCenter; text: root.tIcon; font.pixelSize: 20 }
          Rectangle {
            width: parent.width - 24 - 48 - 24; height: 6; radius: 3
            anchors.verticalCenter: parent.verticalCenter
            color: root.chip
            Rectangle {
              height: parent.height; radius: 3; color: root.fg
              width: parent.width * root.tValue
              Behavior on width { NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic } }
            }
          }
          T {
            width: 48
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: root.tTitle; color: root.fg; font: pill.baseFont
          }
        }

        // ---- Workspace / caps lock flash
        Row {
          anchors.centerIn: parent
          spacing: 10
          opacity: root.takeover === "workspace" || root.takeover === "caps" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(100) } }
          G {
            text: root.tIcon
            color: root.takeover === "caps" ? root.accent : root.dim
            font.pixelSize: 18
            anchors.verticalCenter: parent.verticalCenter
          }
          T {
            text: root.tTitle
            color: root.fg
            font.pixelSize: root.takeover === "caps" ? 15 : 22; font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---- Charger arrival: the battery fills green, a bolt pops in and a
        //      light sweeps across it.
        Item {
          anchors.fill: parent
          opacity: root.takeover === "charging" || root.takeover === "unplugged" ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
          Row {
            anchors.centerIn: parent
            spacing: 14
            scale: root.takeover === "charging" ? 1 : 0.94
            Behavior on scale { SpringAnimation { spring: 4.8; damping: 0.5; epsilon: 0.01 } }
            Item {
              width: 66; height: 32
              anchors.verticalCenter: parent.verticalCenter
              Rectangle {
                x: 62; y: 9; width: 4; height: 14; radius: 2
                color: root.takeover === "charging" ? root.green : root.dim
              }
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
              T {
                text: root.takeover === "charging" ? root.chargeTitle : strings.t("battery.onBattery")
                color: root.takeover === "charging" ? root.green : root.fg
                font.pixelSize: 15; font.bold: true
              }
              T { text: root.powerSubtitle }
            }
          }
        }
        // ================= Page 0: now playing + status =================
        Item {
          x: 16; y: 14; width: parent.width - 32; height: 80
          opacity: view.card0 && root.hasMedia ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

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
            T {
              width: parent.width
              text: root.hasMedia ? root.player.trackTitle : ""
              elide: Text.ElideRight
              color: root.fg; font.pixelSize: 15; font.bold: true
            }
            T {
              width: parent.width
              text: root.hasMedia ? root.player.trackArtist : ""
              elide: Text.ElideRight
            }
          }
          Row {
            anchors { left: art.right; leftMargin: 14; bottom: parent.bottom }
            spacing: 22
            Repeater {
              model: ["prev", "toggle", "next"]
              delegate: G {
                required property string modelData
                text: modelData === "prev" ? "󰒮" : (modelData === "next" ? "󰒭" : (root.playing ? "󰏤" : "󰐊"))
                color: ma.pressed ? root.dim : root.fg
                font.pixelSize: 24
                scale: ma.pressed ? 0.9 : 1
                Behavior on scale { NumberAnimation { duration: Style.duration(80) } }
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

          // A small clock keeps the time and date visible while a track plays.
          // It tucks under the shortcut chips so the card still reads at a glance.
          Item {
            id: miniClock
            anchors { right: parent.right; top: parent.top; topMargin: 30 }
            width: Math.max(miniTime.implicitWidth, miniDate.implicitWidth)
            height: miniTime.implicitHeight + miniDate.implicitHeight + 1
            T {
              id: miniTime
              anchors { right: parent.right; top: parent.top }
              text: Qt.formatTime(clock.date, "h:mm AP")
              color: root.fg; font.pixelSize: 15; font.bold: true
            }
            T {
              id: miniDate
              anchors { right: parent.right; top: miniTime.bottom; topMargin: 1 }
              text: Qt.formatDate(clock.date, "ddd, d MMM")
              font.pixelSize: 10
            }
          }
        }

        // Seek bar with timestamps; click to seek where the player allows it.
        Item {
          x: 18; y: 102; width: parent.width - 36; height: 20
          opacity: view.card0 && root.hasMedia && root.len > 0 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          T {
            id: posText
            anchors.verticalCenter: parent.verticalCenter
            text: root.fmt(root.pos); font.pixelSize: 10
          }
          T {
            id: lenText
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            text: root.fmt(root.len); font.pixelSize: 10
          }
          Rectangle {
            id: track
            anchors { left: posText.right; right: lenText.left; leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
            height: 4; radius: 2; color: root.chip
            Rectangle {
              height: parent.height; radius: 2; color: root.fg
              // length is the full track duration, so the bar and the click
              // target are both a plain fraction of it.
              width: root.len > 0
                ? parent.width * Math.max(0, Math.min(1, root.pos / root.len)) : 0
              Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.Linear } }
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

        // Clock card when nothing is playing.
        Column {
          x: 0; y: 18; width: parent.width
          spacing: 2
          opacity: view.card0 && !root.hasMedia ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          T {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Qt.formatTime(clock.date, "h:mm:ss AP")
            color: root.fg; font.pixelSize: 26; font.bold: true
          }
          T {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Qt.formatDate(clock.date, "dddd, d MMMM")
            font.pixelSize: 13
          }
        }

        // Footer: status toggles on the left, menu shortcuts on the right.
        Item {
          anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: 18; rightMargin: 18; bottomMargin: 20 }
          height: 26
          opacity: view.card0 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(170) } }

          Row {
            spacing: 2
            anchors.verticalCenter: parent.verticalCenter
            RoundChip {
              visible: root.terminalBackgroundAlive && !root.terminalOpen
              box: 24
              glyph: "\ue795"
              tip: strings.t("terminal.title") + (root.terminalBackgroundCommands.length > 0
                ? " · " + root.terminalBackgroundCommands.join(", ") : " · " + strings.t("terminal.backgroundRunning"))
              active: root.terminalBackgroundRunning
              activeFill: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.20)
              ink: root.terminalBackgroundRunning ? root.accent : root.dim
              onHit: root.openTerminal()
            }
            Repeater {
              model: root.statusItems
              delegate: RoundChip {
                required property var modelData
                box: 24
                glyph: modelData.glyph
                tip: modelData.label + (modelData.on ? " · on" : " · off")
                active: modelData.on
                activeFill: modelData.urgent ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.25) : root.chip
                ink: modelData.on ? (modelData.urgent ? root.urgent : root.fg) : Qt.rgba(root.dim.r, root.dim.g, root.dim.b, 0.55)
                onHit: root.pressStatus(modelData.kind)
              }
            }
          }

          Row {
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            spacing: 4
            RoundChip {
              box: 24
              glyph: root.weatherReport ? root.weatherReport.glyph : "󰖐"
              tip: root.weatherReport
                ? root.weatherReport.temp + " · " + root.weatherReport.condition + " · " + strings.t("weather.title")
                : strings.t("weather.title")
              onHit: root.toggleSettingsMenu("weather")
            }
            T {
              visible: root.weatherEnabled && root.weather !== ""
              text: root.weather
              font.pixelSize: 10
              anchors.verticalCenter: parent.verticalCenter
            }
            RoundChip {
              box: 24
              glyph: "󰥔"
              tip: strings.t("clocks.title")
              onHit: root.toggleSettingsMenu("clocks")
            }
            RoundChip {
              box: 24
              glyph: "󱚣"
              ink: root.agentsAlert ? root.urgent : root.fg
              active: root.agentsAlert
              activeFill: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.22)
              tip: strings.t("agents.title") + (root.agentsAlert ? " · " + strings.t("agents.nearLimit") : "")
              onHit: root.toggleSettingsMenu("agents")
            }
          }
        }

        // ================= Page 1: controls =================
        Column {
          x: 16; y: 14; width: parent.width - 32
          spacing: 6
          opacity: view.card1 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

          SliderRow {
            glyph: root.volGlyph()
            label: "Output"
            value: Math.max(0, root.vol)
            readout: root.muted ? "Muted" : Math.round(Math.max(0, root.vol) * 100) + "%"
            dimmed: root.muted
            chevron: root.hasBarEntry("omarchy.audio")
            tip: "Open audio panel"
            panelId: "omarchy.audio"
            onMoved: function(v) { if (root.sink && root.sink.audio) root.sink.audio.volume = v }
            onMute: root.toggleMute()
          }

          SliderRow {
            visible: root.source !== null
            height: visible ? 30 : 0
            glyph: root.micMuted ? "󰍭" : "󰍬"
            label: "Microphone"
            value: Math.max(0, root.micVol)
            readout: root.micMuted ? "Muted" : Math.round(Math.max(0, root.micVol) * 100) + "%"
            dimmed: root.micMuted
            chevron: root.hasBarEntry("omarchy.audio")
            tip: "Open audio panel"
            panelId: "omarchy.audio"
            onMoved: function(v) { if (root.source && root.source.audio) root.source.audio.volume = v }
            onMute: root.toggleMicMute()
          }

          SliderRow {
            visible: root.brightnessAvailable
            height: visible ? 30 : 0
            glyph: "󰃠"
            label: "Display"
            value: Math.max(0, root.brightVal)
            readout: Math.round(Math.max(0, root.brightVal) * 100) + "%"
            stepSize: 0.01
            live: false
            chevron: root.hasBarEntry("omarchy.monitor")
            tip: "Open display panel"
            panelId: "omarchy.monitor"
            onReleased: function(v) { Quickshell.execDetached(["omarchy-brightness-display", "--no-osd", Math.round(v * 100) + "%"]) }
          }

          Row {
            spacing: 8
            visible: root.footerPanels.length > 0
            Repeater {
              model: root.footerPanels
              delegate: RoundChip {
                required property var modelData
                box: 26
                glyph: modelData.glyph
                tip: modelData.label + " panel"
                onHit: root.openPanel(modelData.id)
              }
            }
          }

          // Other bar widgets. These are discovered from the live bar layout,
          // so a third-party plugin gets a chip without the Island knowing
          // about it in advance. Wrapping keeps a crowded bar inside the card.
          Flow {
            width: parent.width
            spacing: 8
            visible: root.barWidgets.length > 0
            height: visible ? implicitHeight : 0
            Repeater {
              model: root.barWidgets
              delegate: RoundChip {
                required property var modelData
                box: 26
                glyph: modelData.glyph
                tip: modelData.label + (modelData.category !== "" ? " · " + modelData.category : "")
                onHit: root.openPanel(modelData.id)
              }
            }
          }

          // System tray: one chip per running app. Left click runs the primary
          // action, middle the secondary, right the app's own D-Bus menu.
          Item {
            visible: root.trayRowVisible
            width: parent.width; height: visible ? 28 : 0
            T { id: trayCaption; anchors.verticalCenter: parent.verticalCenter; text: "Apps"; font.pixelSize: 10 }
            Row {
              anchors { left: trayCaption.right; leftMargin: 12; right: parent.right; verticalCenter: parent.verticalCenter }
              spacing: 6
              Repeater {
                model: root.trayVisibleItems
                delegate: Rectangle {
                  required property var modelData
                  width: 28; height: 28; radius: 8
                  color: trayChip.containsMouse ? root.chip : "transparent"
                  Behavior on color { ColorAnimation { duration: Style.duration(80) } }
                  TrayGlyph { anchors.centerIn: parent; width: 17; height: 17; icon: modelData.icon }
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
              Rectangle {
                visible: root.trayOverflow > 0
                width: 28; height: 28; radius: 8
                color: overflowMouse.containsMouse ? root.chip : "transparent"
                T { anchors.centerIn: parent; text: "+" + root.trayOverflow; font.pixelSize: 10 }
                MouseArea {
                  id: overflowMouse
                  anchors.fill: parent; hoverEnabled: true
                  onEntered: root.showTip("More tray apps in the bar", parent)
                  onExited: root.hideTip(parent)
                }
              }
            }
          }
        }
        // ================= Page 2: quick launch + system glance =================
        Row {
          x: 0; y: 16; width: parent.width
          spacing: 14
          leftPadding: (parent.width - (6 * 40 + 5 * 14)) / 2
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          Repeater {
            model: [
              { g: "󰹑", n: "Screenshot", c: ["omarchy", "capture", "screenshot"] },
              { g: "󰈊", n: "Color picker", c: ["hyprpicker", "-a"] },
              { g: "󰅌", n: "Clipboard history", c: ["omarchy", "menu", "clipboard"] },
              { g: "󰞅", n: "Emoji picker", c: ["omarchy", "menu", "emoji"] },
              { g: "󰊄", n: "Copy text from screen", c: ["omarchy", "capture", "text"] },
              { g: "󰌾", n: "Lock screen", c: ["omarchy", "system", "lock"] }
            ]
            delegate: RoundChip {
              required property var modelData
              box: 40
              glyphSize: 18
              glyph: modelData.g
              tip: modelData.n
              onHit: root.launch(modelData.c)
            }
          }
        }

        // System glance: CPU sparkline, memory bar, network rates.
        Row {
          x: 18; y: 72; width: parent.width - 36; height: 52
          spacing: 14
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

          Item {
            width: (parent.width - 28) / 3; height: parent.height
            T { text: "CPU"; font.pixelSize: 10 }
            T { anchors.right: parent.right; text: Math.round(root.cpuNow * 100) + "%"; color: root.fg; font.pixelSize: 11; font.bold: true }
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
            T { text: "RAM"; font.pixelSize: 10 }
            T { anchors.right: parent.right; text: root.memNow + "%"; color: root.fg; font.pixelSize: 11; font.bold: true }
            Rectangle {
              anchors { left: parent.left; right: parent.right; bottom: parent.bottom; bottomMargin: 12 }
              height: 8; radius: 4; color: root.chip
              Rectangle {
                height: parent.height; radius: 4
                color: root.memNow > 85 ? root.urgent : root.accent
                width: parent.width * root.memNow / 100
                Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
              }
            }
          }

          Item {
            width: (parent.width - 28) / 3; height: parent.height
            T { text: "NET"; font.pixelSize: 10 }
            Column {
              anchors { right: parent.right; bottom: parent.bottom }
              spacing: 3
              T { anchors.right: parent.right; text: "↓ " + root.rate(root.rxRate); color: root.fg; font.pixelSize: 11 }
              T { anchors.right: parent.right; text: "↑ " + root.rate(root.txRate); font.pixelSize: 11 }
            }
          }
        }

        // Opacity: drag to change how see-through the pill is; saved on release.
        Row {
          x: 18; y: 134; width: parent.width - 36; height: 20
          spacing: 10
          opacity: view.card2 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          T { id: opLabel; anchors.verticalCenter: parent.verticalCenter; text: "Opacity"; font.pixelSize: 10 }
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
              Behavior on scale { NumberAnimation { duration: Style.duration(80) } }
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
          T { id: opValue; anchors.verticalCenter: parent.verticalCenter; width: 30; horizontalAlignment: Text.AlignRight; text: Math.round(root.bodyOpacity * 100) + "%"; color: root.fg; font.pixelSize: 11 }
        }

        // ---- Hidden settings menu, outside the page carousel.
        Item {
          id: settingsMenuRoot
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: root.settingsMenuOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

          Item {
            x: 18; y: 14; width: parent.width - 36; height: 34
            G {
              id: settingsGlyphText
              anchors { left: parent.left; verticalCenter: parent.verticalCenter }
              text: root.settingsGlyph
              font.pixelSize: 23
            }
            Row {
              id: settingsHeaderActions
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              spacing: 10
              T {
                visible: root.settingsFocus === "battery"
                text: root.batteryPresent ? Commons.I18n.formatNumber(Math.round(root.batteryFraction * 100)) + "%" : "—"
                color: root.fg; font.pixelSize: 22; font.bold: true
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
              IconBtn {
                visible: root.settingsFocus === "weather" || root.settingsFocus === "clocks"
                  || root.settingsFocus === "agents"
                glyph: "󰑓"; box: 24; ink: root.dim
                tip: strings.t("menu.refresh")
                anchors.verticalCenter: parent.verticalCenter
                onHit: {
                  if (root.settingsFocus === "weather") root.refreshWeather(true)
                  else if (root.settingsFocus === "agents") root.refreshAgents()
                  else root.refreshStatus()
                }
              }
              IconBtn { glyph: "󰅖"; box: 24; ink: root.dim; anchors.verticalCenter: parent.verticalCenter; onHit: root.closeSettingsMenu() }
            }
            Column {
              anchors {
                left: settingsGlyphText.right; leftMargin: 10
                right: settingsHeaderActions.left; rightMargin: 12
                verticalCenter: parent.verticalCenter
              }
              spacing: 2
              T { width: parent.width; text: root.settingsTitle; elide: Text.ElideRight; color: root.fg; font.pixelSize: 13; font.bold: true }
              T { width: parent.width; text: root.settingsStatus; elide: Text.ElideRight; font.pixelSize: 10 }
            }
          }

          // ---- Battery section: level, readings, 24-hour chart, profiles.
          Rectangle {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 56; width: parent.width - 36; height: 6; radius: 3
            color: root.chip
            Rectangle {
              width: parent.width * root.batteryFraction; height: parent.height; radius: 3
              color: root.batteryFraction <= 0.15 ? root.urgent : root.accent
              Behavior on width { NumberAnimation { duration: Style.duration(150); easing.type: Easing.OutCubic } }
            }
          }
          Row {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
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
                T { width: parent.width; text: modelData.label; font.pixelSize: 9; elide: Text.ElideRight }
                T { width: parent.width; text: modelData.value; color: root.fg; font.pixelSize: 12; elide: Text.ElideRight }
              }
            }
          }
          Item {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 108; width: parent.width - 36; height: 12
            T { anchors.verticalCenter: parent.verticalCenter; text: strings.t("battery.history").toUpperCase(); font.pixelSize: 8 }
            T {
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              text: strings.t("battery.usage24h")
                .arg(Commons.I18n.formatNumber(Math.floor(root.batteryHistory.screen / 3600)))
                .arg(Commons.I18n.formatNumber(Math.floor((root.batteryHistory.screen % 3600) / 60)))
                .arg(Commons.I18n.formatNumber(Math.round(root.batteryHistory.used)))
              font.pixelSize: 9
            }
          }
          Item {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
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
          T {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 184; text: strings.t("battery.powerProfile").toUpperCase(); font.pixelSize: 8
          }
          Row {
            opacity: root.settingsFocus === "battery" ? 1 : 0
            visible: opacity > 0.01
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
                T {
                  anchors.centerIn: parent
                  text: modelData === "power-saver" ? strings.t("battery.profilePowerSaver")
                    : (modelData === "balanced" ? strings.t("battery.profileBalanced")
                    : (modelData === "performance" ? strings.t("battery.profilePerformance")
                    : modelData.charAt(0).toUpperCase() + modelData.slice(1)))
                  color: root.fg; font.pixelSize: 9
                }
                MouseArea { anchors.fill: parent; onClicked: root.setPowerProfile(modelData) }
              }
            }
          }

          // ---- Wi-Fi section: nearby and saved networks, connected first.
          Column {
            opacity: root.settingsFocus === "wifi" && !root.wifiPromptOpen ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 2
            Item {
              width: parent.width; height: 16
              T { anchors.verticalCenter: parent.verticalCenter; text: strings.t("wifi.networks"); font.pixelSize: 9 }
              T {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: root.wifiNetworkRows.length > 0 ? strings.t("wifi.available").arg(root.wifiNetworkRows.length) : ""
                font.pixelSize: 9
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
                  delegate: MenuRow {
                    required property var modelData
                    rowData: modelData
                    glyph: root.wifiSignalGlyph(modelData.signal)
                    name: modelData.ssid
                    connected: modelData.connected
                    detail: modelData.connected ? strings.t("wifi.connected")
                      : (modelData.known ? strings.t("wifi.saved")
                      : (modelData.secured ? "󰌾" : ""))
                    onActivated: root.pressWifiRow(modelData)
                    onMenu: {
                      var p = mapToItem(settingsMenuRoot, 0, 0)
                      root.openSettingsContext("wifi", modelData, p.x, p.y)
                    }
                  }
                }
              }
            }
            T {
              width: parent.width
              visible: root.wifiNetworkRows.length === 0
              text: !root.wifiTogglable ? strings.t("wifi.unavailable")
                : !Networking.wifiEnabled ? strings.t("wifi.turnOnToScan")
                : strings.t("wifi.none")
              wrapMode: Text.WordWrap
              font.pixelSize: 10
            }
          }
          // ---- Passphrase form for a new secured network. It replaces the list
          //      inside the same card, so the island keeps its shape.
          Column {
            opacity: root.settingsFocus === "wifi" && root.wifiPromptOpen ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 7
            T {
              width: parent.width
              text: strings.t("wifi.connectTitle").arg(root.wifiPromptSsid)
              elide: Text.ElideRight
              color: root.fg; font.pixelSize: 12; font.weight: Font.DemiBold
            }
            T { visible: root.wifiPromptEnterprise; text: strings.t("wifi.username"); font.pixelSize: 9 }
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
            T { text: strings.t("wifi.password"); font.pixelSize: 9 }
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
            T {
              width: parent.width
              visible: root.wifiPromptError !== ""
              text: root.wifiPromptError
              wrapMode: Text.WordWrap
              color: root.urgent; font.pixelSize: 9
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
                  T { anchors.centerIn: parent; text: strings.t("wifi.cancel"); font.pixelSize: 11 }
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
                  T {
                    anchors.centerIn: parent
                    text: root.wifiPromptBusy ? strings.t("wifi.connecting") : strings.t("wifi.connect")
                    color: Qt.rgba(0, 0, 0, 0.9)
                    font.pixelSize: 11; font.weight: Font.DemiBold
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
          Column {
            opacity: root.settingsFocus === "bluetooth" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 2
            Item {
              width: parent.width; height: 16
              T {
                anchors.verticalCenter: parent.verticalCenter
                text: root.btAdapter && root.btAdapter.discovering ? strings.t("bluetooth.scanning") : strings.t("bluetooth.paired")
                font.pixelSize: 9
              }
              T {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: root.bluetoothRows.length > 0 ? strings.t("bluetooth.available").arg(root.bluetoothRows.length) : ""
                font.pixelSize: 9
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
                  delegate: MenuRow {
                    required property var modelData
                    rowData: modelData
                    glyph: modelData.connected ? "󰂱" : "󰂯"
                    name: modelData.name
                    connected: modelData.connected
                    detail: modelData.connected
                      ? (modelData.battery >= 0
                        ? Commons.I18n.formatNumber(Math.round(modelData.battery * 100)) + "%"
                        : strings.t("bluetooth.connected"))
                      : (modelData.known ? strings.t("bluetooth.saved") : strings.t("bluetooth.availableOne"))
                    onActivated: root.pressBluetoothRow(modelData)
                    onMenu: {
                      var p = mapToItem(settingsMenuRoot, 0, 0)
                      root.openSettingsContext("bluetooth", modelData, p.x, p.y)
                    }
                  }
                }
              }
            }
            T {
              width: parent.width
              visible: root.bluetoothRows.length === 0
              text: !root.btAdapter ? strings.t("bluetooth.noAdapter")
                : !root.btAdapter.enabled ? strings.t("bluetooth.turnOnToScan")
                : strings.t("bluetooth.none")
              wrapMode: Text.WordWrap
              font.pixelSize: 10
            }
          }

          // ---- Weather section: current conditions and the next days.
          Column {
            opacity: root.settingsFocus === "weather" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 12

            Row {
              width: parent.width; height: 56; spacing: 12
              G {
                anchors.verticalCenter: parent.verticalCenter
                text: root.weatherReport ? root.weatherReport.glyph : "󰖐"
                color: root.weatherReport ? root.accent : root.dim
                font.pixelSize: 40
              }
              Column {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - 64
                spacing: 1
                T {
                  text: root.weatherReport ? root.weatherReport.temp : "—"
                  color: root.fg; font.pixelSize: 28; font.bold: true
                }
                T {
                  width: parent.width
                  text: root.weatherReport ? root.weatherReport.condition : strings.t("weather.updating")
                  elide: Text.ElideRight
                  color: root.fg; font.pixelSize: 12
                }
                T {
                  width: parent.width
                  text: root.weatherReport && root.weatherReport.location !== ""
                    ? root.weatherReport.location : strings.t("weather.local")
                  elide: Text.ElideRight
                  font.pixelSize: 9
                }
              }
            }

            Row {
              width: parent.width; height: 28; spacing: 8
              Repeater {
                model: root.weatherDetails
                delegate: Column {
                  required property var modelData
                  width: (parent.width - 24) / 4
                  spacing: 2
                  T { width: parent.width; text: modelData.label; font.pixelSize: 8; elide: Text.ElideRight }
                  T { width: parent.width; text: modelData.value; color: root.fg; font.pixelSize: 11; elide: Text.ElideRight }
                }
              }
            }

            Item {
              width: parent.width; height: 12
              T {
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("weather.forecast").toUpperCase(); font.pixelSize: 8
              }
              T {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                visible: root.weatherLoading
                text: strings.t("weather.updating"); font.pixelSize: 9
              }
            }

            Row {
              width: parent.width; height: 46; spacing: 8
              Repeater {
                model: root.weatherDays
                delegate: Column {
                  required property var modelData
                  width: (parent.width - 16) / 3
                  spacing: 1
                  T {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: modelData.label; font.pixelSize: 9
                  }
                  G {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: modelData.glyph; font.pixelSize: 18
                  }
                  T {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: modelData.high + " / " + modelData.low
                    color: root.fg; font.pixelSize: 10
                  }
                }
              }
            }

            T {
              width: parent.width
              visible: root.weatherError !== ""
              text: root.weatherError
              wrapMode: Text.WordWrap
              font.pixelSize: 10
            }
          }

          // ---- World clock section: home on top, then every configured zone.
          Column {
            opacity: root.settingsFocus === "clocks" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 2

            Item {
              width: parent.width; height: 16
              T {
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("clocks.cities").toUpperCase(); font.pixelSize: 9
              }
              T {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: root.clockZones.length + ""; font.pixelSize: 9
              }
            }

            Flickable {
              id: clockList
              width: parent.width
              height: Math.min(clockColumn.implicitHeight, root.maxCardH - 54 - 16 - 8)
              contentWidth: width
              contentHeight: clockColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              Column {
                id: clockColumn
                width: clockList.width
                spacing: 2
                Repeater {
                  model: root.clockRows
                  delegate: Item {
                    required property var modelData
                    width: parent.width; height: 38
                    G {
                      id: clockDayGlyph
                      anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                      text: modelData.day ? "󰖙" : "󰖔"
                      color: modelData.day ? root.accent : root.dim
                      font.pixelSize: 14
                    }
                    Column {
                      anchors {
                        left: clockDayGlyph.right; leftMargin: 10
                        right: clockTime.left; rightMargin: 10
                        verticalCenter: parent.verticalCenter
                      }
                      spacing: 1
                      T {
                        width: parent.width
                        text: modelData.label
                        elide: Text.ElideRight
                        color: root.fg; font.pixelSize: 11; font.bold: true
                      }
                      T {
                        width: parent.width
                        text: modelData.sub
                        elide: Text.ElideRight
                        font.pixelSize: 8
                      }
                    }
                    Column {
                      id: clockTime
                      anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                      width: 74
                      spacing: 1
                      T {
                        width: parent.width
                        horizontalAlignment: Text.AlignRight
                        text: modelData.time
                        color: root.fg; font.pixelSize: 16; font.bold: true
                      }
                      T {
                        width: parent.width
                        horizontalAlignment: Text.AlignRight
                        text: modelData.offset
                        visible: modelData.offset !== ""
                        font.pixelSize: 8
                      }
                    }
                  }
                }
              }
            }

            T {
              width: parent.width
              visible: root.clockZones.length === 0
              text: strings.t("clocks.empty")
              wrapMode: Text.WordWrap
              font.pixelSize: 10
            }
          }

          // ---- AI usage section: the stock collector's records, compact.
          Column {
            opacity: root.settingsFocus === "agents" ? 1 : 0
            visible: opacity > 0.01
            x: 18; y: 54; width: parent.width - 36
            spacing: 3

            Item {
              width: parent.width; height: 18
              T {
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("agents.header").toUpperCase(); font.pixelSize: 10
              }
              T {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: IslandMenus.formatTokens(IslandMenus.totalToday(root.agentRows)) + " " + strings.t("agents.today")
                font.pixelSize: 10
              }
            }

            Flickable {
              id: agentList
              width: parent.width
              height: Math.min(agentColumn.implicitHeight, root.maxCardH - 54 - 16 - 8)
              contentWidth: width
              contentHeight: agentColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.VerticalFlick
              interactive: contentHeight > height
              Column {
                id: agentColumn
                width: agentList.width
                spacing: 2
                Repeater {
                  model: root.agentRows
                  delegate: Item {
                    required property var modelData
                    width: parent.width; height: modelData.limits.length > 0 ? 60 : 48
                    T {
                      anchors { left: parent.left; top: parent.top }
                      width: parent.width - 100
                      text: modelData.name
                      elide: Text.ElideRight
                      color: root.fg; font.pixelSize: 12; font.bold: true
                    }
                    T {
                      anchors { right: parent.right; top: parent.top }
                      text: modelData.todayText
                      color: root.fg; font.pixelSize: 10
                    }
                    T {
                      anchors { left: parent.left; top: parent.top; topMargin: 18 }
                      width: parent.width - 100
                      text: modelData.status !== "" ? modelData.status
                        : (modelData.tier !== "" ? modelData.tier : strings.t("agents.noLimits"))
                      elide: Text.ElideRight
                      font.pixelSize: 9
                    }
                    Column {
                      anchors { right: parent.right; top: parent.top; topMargin: 19 }
                      width: 92
                      spacing: 2
                      visible: modelData.limits.length > 0
                      T {
                        width: parent.width
                        horizontalAlignment: Text.AlignRight
                        text: modelData.limitLabel + " "
                          + Math.round(modelData.limitPercent * 100) + "%"
                        color: modelData.limitPercent >= 0.9 ? root.urgent : root.dim
                        font.pixelSize: 9
                      }
                      Rectangle {
                        width: parent.width; height: 4; radius: 2; color: root.chip
                        Rectangle {
                          width: parent.width * IslandMenus.clamp01(modelData.limitPercent)
                          height: parent.height; radius: 2
                          color: modelData.limitPercent >= 0.9 ? root.urgent : root.accent
                        }
                      }
                      T {
                        width: parent.width
                        horizontalAlignment: Text.AlignRight
                        visible: IslandMenus.formatResetAt(modelData.limitResetAt, clock.date.getTime()) !== ""
                        text: IslandMenus.formatResetAt(modelData.limitResetAt, clock.date.getTime())
                        font.pixelSize: 9
                        elide: Text.ElideRight
                      }
                    }
                    T {
                      anchors { right: parent.right; top: parent.top; topMargin: 19 }
                      visible: modelData.limits.length === 0 && modelData.balanceText !== ""
                      text: modelData.balanceText + " " + strings.t("agents.left")
                      color: root.fg; font.pixelSize: 10
                    }
                    T {
                      anchors { right: parent.right; top: parent.top; topMargin: 19 }
                      visible: modelData.limits.length === 0 && modelData.balanceText === ""
                        && modelData.spendText !== ""
                      text: modelData.spendText
                      color: root.fg; font.pixelSize: 10
                    }
                  }
                }
              }
            }

            T {
              width: parent.width
              visible: root.agentRows.length === 0
              text: root.agentsLoading ? strings.t("agents.reading") : strings.t("agents.empty")
              wrapMode: Text.WordWrap
              font.pixelSize: 10
            }
          }

          // ---- Row action menu: floats over the list so the card stays put.
          Item {
            id: settingsContextLayer
            visible: root.settingsContextOpen
            z: 30
            x: 0; y: 46; width: parent.width; height: parent.height - 46
            MouseArea { anchors.fill: parent; onClicked: root.closeSettingsContext() }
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
                    T {
                      anchors { left: parent.left; leftMargin: 10; right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                      text: modelData.label
                      elide: Text.ElideRight
                      color: modelData.danger ? root.urgent : root.fg
                      font.pixelSize: 11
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
        // One app's own D-Bus menu, drawn inside the island.
        Item {
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: root.trayMenuOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(130) } }

          Item {
            x: 18; y: 12; width: parent.width - 36; height: 32
            Row {
              id: trayHeaderRow
              anchors { left: parent.left; right: trayClose.left; rightMargin: 10; verticalCenter: parent.verticalCenter }
              spacing: 8
              IconBtn {
                id: trayBack
                visible: root.trayMenuDepth > 0
                box: 24
                glyph: "󰅁"
                anchors.verticalCenter: parent.verticalCenter
                onHit: root.leaveTraySubmenu()
              }
              T {
                width: trayHeaderRow.width - (root.trayMenuDepth > 0 ? 32 : 0)
                text: root.trayMenuTitle
                elide: Text.ElideRight
                color: root.fg; font.pixelSize: 13; font.bold: true
              }
            }
            IconBtn {
              id: trayClose
              box: 24
              glyph: "󰅖"
              ink: root.dim
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              onHit: root.closeTrayMenu()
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
                    anchors { left: parent.left; right: parent.right; leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
                    height: 1
                    color: root.dim; opacity: 0.25
                  }
                  Rectangle {
                    visible: !modelData.isSeparator
                    anchors.fill: parent
                    radius: 6
                    color: trayEntryMouse.containsMouse && modelData.enabled ? root.chip : "transparent"
                  }
                  G {
                    visible: !modelData.isSeparator && modelData.buttonType !== QsMenuButtonType.None
                    width: 18
                    anchors { left: parent.left; leftMargin: 4; verticalCenter: parent.verticalCenter }
                    horizontalAlignment: Text.AlignHCenter
                    text: modelData.checkState === Qt.Checked ? "󰄬" : ""
                    font.pixelSize: 11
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
                  T {
                    visible: !modelData.isSeparator
                    anchors {
                      left: parent.left
                      leftMargin: trayEntryIcon.visible ? 46
                        : (modelData.buttonType !== QsMenuButtonType.None ? 26 : 12)
                      right: traySubmenuGlyph.left; rightMargin: 8
                      verticalCenter: parent.verticalCenter
                    }
                    text: modelData.text
                    elide: Text.ElideRight
                    color: root.fg; font.pixelSize: 11
                  }
                  G {
                    id: traySubmenuGlyph
                    visible: !modelData.isSeparator && modelData.hasChildren
                    anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "󰅂"
                    color: root.dim; font.pixelSize: 11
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

        // ================= Page 3: lyrics =================
        Item {
          x: 0; y: 0; width: parent.width; height: parent.height
          opacity: view.card3 ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

          T {
            x: 18; y: 12; width: parent.width - 36
            text: root.hasMedia ? (root.player.trackArtist !== "" ? root.player.trackArtist + " — " + root.player.trackTitle : root.player.trackTitle) : ""
            elide: Text.ElideRight
            font.pixelSize: 11
          }

          // The whole stack of synced lines; the column slides so the line
          // being sung sits in the middle. Click a line to seek to it.
          Item {
            id: lyricCard
            x: 18; y: 30; width: parent.width - 36; height: parent.height - 56
            clip: true
            visible: root.hasSyncedLines
            readonly property real lineH: 34
            Column {
              width: parent.width
              spacing: 4
              y: lyricCard.height / 2 - lyricCard.lineH / 2 - root.lyricIndex * (lyricCard.lineH + spacing)
              Behavior on y { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
              Repeater {
                model: root.hasSyncedLines ? root.lyrics.lines : []
                delegate: T {
                  required property int index
                  required property var modelData
                  readonly property int dist: Math.abs(index - root.lyricIndex)
                  width: parent ? parent.width : 0
                  height: lyricCard.lineH
                  verticalAlignment: Text.AlignVCenter
                  wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                  maximumLineCount: 2
                  text: modelData.text
                  elide: Text.ElideRight
                  color: dist === 0 ? root.fg : root.dim
                  opacity: dist === 0 ? 1 : Math.max(0.3, 0.85 - dist * 0.2)
                  font.pixelSize: dist === 0 ? 14 : 12; font.bold: dist === 0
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

          // Plain lyrics when the track has no timestamps, then placeholders
          // for instrumental tracks, misses and idle.
          T {
            x: 18; y: 30; width: parent.width - 36; height: parent.height - 56
            visible: !root.hasSyncedLines && root.hasPlainLines
            text: root.lyrics ? root.lyrics.plain : ""
            wrapMode: Text.Wrap
            color: root.fg
          }
          T {
            anchors.centerIn: parent
            visible: !root.hasSyncedLines && !root.hasPlainLines
            text: !root.hasMedia ? "Nothing playing"
              : (root.lyrics && root.lyrics.instrumental ? "Instrumental"
              : (root.lyrics ? "No lyrics found" : "Looking up lyrics…"))
            font.pixelSize: 13
          }
        }

        // Page dots, shared by both cards; click to switch.
        Row {
          anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 7 }
          spacing: 6
          opacity: root.takeover === "" && root.expanded && !root.settingsMenuOpen && !root.trayMenuOpen && !root.launcherOpen && !root.terminalOpen ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          Repeater {
            model: root.pageCount
            delegate: Rectangle {
              required property int index
              width: root.page === index ? 14 : 5; height: 5; radius: 2.5
              color: root.page === index ? root.fg : root.dim
              Behavior on width { NumberAnimation { duration: Style.duration(130); easing.type: Easing.OutCubic } }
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

        // Shortcuts are part of the island surface, not the bar: battery,
        // Wi-Fi and Bluetooth sit in the card's top-right corner.
        Row {
          id: settingsShortcutButtons
          x: parent.width - width - 16
          y: 14
          width: 110; height: 24
          spacing: 4
          z: 10
          visible: root.takeover === "" && root.expanded && !root.settingsMenuOpen && !root.trayMenuOpen && !root.launcherOpen && !root.terminalOpen && root.page === 0
          Rectangle {
            width: 54; height: 24; radius: 12; color: root.chip
            Row {
              anchors.centerIn: parent
              spacing: 3
              G {
                text: root.batteryPresent ? root.batteryGlyph : "󰂑"
                color: root.batteryFraction <= 0.15 ? root.urgent : root.fg
                font.pixelSize: 14
                anchors.verticalCenter: parent.verticalCenter
              }
              T {
                visible: root.batteryPresent
                text: Commons.I18n.formatNumber(Math.round(root.batteryFraction * 100)) + "%"
                color: root.fg; font.pixelSize: 10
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
          RoundChip {
            box: 24
            glyph: root.connectedWifi ? "󰤨" : (Networking.wifiEnabled ? "󰤭" : "󰤮")
            ink: root.connectedWifi ? root.fg : root.dim
            tip: "Wi-Fi settings"
            onHit: root.toggleSettingsMenu("wifi")
          }
          RoundChip {
            box: 24
            glyph: root.btConnectedName !== "" ? "󰂱" : (root.btAdapter && root.btAdapter.enabled ? "󰂯" : "󰂲")
            ink: root.btAdapter && root.btAdapter.enabled ? root.fg : root.dim
            tip: "Bluetooth settings"
            onHit: root.toggleSettingsMenu("bluetooth")
          }
        }

        // ================= Quick terminal: pill-sized terminal surface =================
        Item {
          id: terminalView
          anchors.fill: parent
          z: 25
          opacity: root.terminalOpen ? 1 : 0
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: Style.duration(130); easing.type: Easing.OutCubic } }

          FocusScope {
            id: terminalFocus
            anchors.fill: parent
            focus: root.terminalOpen
            Keys.onPressed: function(event) { root.terminalKeyPressed(event) }
            SpringAnimation { id: terminalConfirmSpring; target: terminalFocus; property: "scale"; to: 1.0; spring: 4.8; damping: 0.45; epsilon: 0.005 }

            Rectangle {
              x: 0; y: 0; width: parent.width; height: root.terminalHeaderHeight
              color: "transparent"

              Rectangle {
                anchors { left: parent.left; leftMargin: 16; verticalCenter: parent.verticalCenter }
                width: 30; height: 30; radius: 9
                color: root.terminalRunning ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.10) : "transparent"
                G {
                  anchors.centerIn: parent
                  text: "\ue795"; color: root.terminalRunning ? root.accent : root.dim; font.pixelSize: 19
                }
              }
              Column {
                anchors { left: parent.left; leftMargin: 54; verticalCenter: parent.verticalCenter; right: terminalActions.left; rightMargin: 8 }
                spacing: 1
                T { text: strings.t("terminal.title"); color: root.fg; font.pixelSize: 13; font.bold: true }
                Row {
                  spacing: 5
                  Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 5; height: 5; radius: 2.5
                    color: root.terminalError !== "" ? root.urgent : (root.terminalRunning ? root.green : root.dim)
                    SequentialAnimation on opacity {
                      running: root.terminalRunning && root.terminalError === ""
                      loops: Animation.Infinite
                      NumberAnimation { to: 0.35; duration: 780; easing.type: Easing.InOutSine }
                      NumberAnimation { to: 1.0; duration: 780; easing.type: Easing.InOutSine }
                    }
                  }
                  T {
                    width: Math.max(80, root.terminalWidth - 320)
                    text: root.terminalError !== "" ? root.terminalError
                      : (root.terminalConfirm ? strings.t("terminal.choose")
                      : (root.terminalStatus + (root.terminalBackgroundCount > 0 ? " · " + root.terminalBackgroundCount + " background" : "")))
                    color: root.terminalError !== "" ? root.urgent : root.dim
                    font.pixelSize: 9; elide: Text.ElideRight
                  }
                }
              }
              Row {
                id: terminalActions
                anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                spacing: 4
                IconBtn { box: 26; glyph: "󰆏"; ink: root.dim; tip: strings.t("terminal.copy"); onHit: root.terminalCopy() }
                IconBtn { box: 26; glyph: "󰅖"; ink: root.dim; tip: strings.t("terminal.clear"); onHit: root.clearTerminal() }
                IconBtn { visible: root.terminalRunning; box: 26; glyph: "󰜺"; ink: root.orange; tip: strings.t("terminal.cancel"); onHit: root.cancelTerminal() }
                IconBtn { box: 26; glyph: "󰆴"; ink: root.dim; tip: strings.t("terminal.kill"); onHit: root.killTerminal() }
                Rectangle {
                  width: 36; height: 20; radius: 10
                  color: terminalEscMouse.containsMouse ? root.chip : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06)
                  T { anchors.centerIn: parent; text: "esc"; font.pixelSize: 9; color: root.dim }
                  MouseArea { id: terminalEscMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.closeTerminal() }
                }
              }
            }

            Rectangle {
              id: terminalBody
              x: root.terminalMargin; y: root.terminalHeaderHeight; width: root.terminalBodyWidth; height: root.terminalBodyHeight
              radius: 0; color: "#000000"; border.width: 0; clip: true

              // Base screen. One rich-text row per line, plus only the background
              // runs that differ from black. This replaces a delegate per cell.
              Item {
                anchors.fill: parent
                opacity: root.terminalDimmed ? 0.22 : 1
                Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

                Repeater {
                  model: root.terminalRows
                  delegate: Item {
                    required property int index
                    x: 0; y: index * root.terminalCellH
                    width: terminalBody.width; height: root.terminalCellH

                    Repeater {
                      model: root.terminalRowsBackground[index] || []
                      delegate: Rectangle {
                        required property var modelData
                        x: modelData.x * root.terminalCellW
                        y: 0
                        width: modelData.w * root.terminalCellW
                        height: root.terminalCellH
                        color: modelData.c
                      }
                    }
                    Text {
                      width: parent.width; height: parent.height
                      text: root.terminalRowsHtml[index] || ""
                      textFormat: Text.RichText
                      wrapMode: Text.NoWrap
                      clip: true
                      verticalAlignment: Text.AlignVCenter
                      font.family: Style.font.family
                      font.pixelSize: root.terminalFontSize
                      renderType: Text.NativeRendering
                    }
                  }
                }
              }

              // The `tui` escape menu is composited over the dimmed shell, so the
              // terminal is still readable behind it.
              Item {
                id: terminalOverlayItem
                visible: root.terminalOverlay !== null
                x: root.terminalOverlay ? Number(root.terminalOverlay.x) * root.terminalCellW : 0
                y: root.terminalOverlay ? Number(root.terminalOverlay.y) * root.terminalCellH : 0
                width: root.terminalOverlay ? Number(root.terminalOverlay.columns) * root.terminalCellW : 0
                height: root.terminalOverlay ? Number(root.terminalOverlay.rows) * root.terminalCellH : 0
                clip: true
                z: 4

                Rectangle {
                  anchors.fill: parent
                  color: root.terminalOverlay && root.terminalOverlay.background ? root.terminalOverlay.background : "#141414"
                }

                Repeater {
                  model: root.terminalOverlay ? root.terminalOverlay.lines : []
                  delegate: Item {
                    required property var modelData
                    x: 0; y: modelData.y * root.terminalCellH
                    width: terminalOverlayItem.width; height: root.terminalCellH

                    Repeater {
                      model: modelData.b || []
                      delegate: Rectangle {
                        required property var modelData
                        x: modelData.x * root.terminalCellW
                        y: 0
                        width: modelData.w * root.terminalCellW
                        height: root.terminalCellH
                        color: modelData.c
                      }
                    }
                    Text {
                      width: parent.width; height: parent.height
                      text: modelData.h || ""
                      textFormat: Text.RichText
                      wrapMode: Text.NoWrap
                      clip: true
                      verticalAlignment: Text.AlignVCenter
                      font.family: Style.font.family
                      font.pixelSize: root.terminalFontSize
                      renderType: Text.NativeRendering
                    }
                  }
                }
              }

              Rectangle {
                visible: !root.terminalConfirm && root.terminalCursor !== null
                  && root.terminalCursor.x >= 0 && root.terminalCursor.x < root.terminalColumns
                  && root.terminalCursor.y >= 0 && root.terminalCursor.y < root.terminalRows
                x: root.terminalCursor ? Number(root.terminalCursor.x) * root.terminalCellW : 0
                y: root.terminalCursor ? Number(root.terminalCursor.y) * root.terminalCellH : 0
                width: root.terminalCellW; height: root.terminalCellH
                color: root.accent; opacity: 0.28; z: 5
                SequentialAnimation on opacity {
                  running: visible
                  loops: Animation.Infinite
                  NumberAnimation { to: 0.06; duration: 620; easing.type: Easing.InOutSine }
                  NumberAnimation { to: 0.30; duration: 620; easing.type: Easing.InOutSine }
                }
              }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: false
                onClicked: {
                  root.terminalSend({ type: "click", x: Math.floor(mouse.x / root.terminalCellW), y: Math.floor(mouse.y / root.terminalCellH) })
                  terminalFocus.forceActiveFocus()
                }
                onWheel: function(wheel) {
                  root.terminalSend({
                    type: "wheel", x: Math.floor(wheel.x / root.terminalCellW), y: Math.floor(wheel.y / root.terminalCellH),
                    direction: wheel.angleDelta.y > 0 ? "up" : "down"
                  })
                  wheel.accepted = true
                }
              }
            }

            Row {
              id: terminalFooter
              x: root.terminalMargin; y: root.terminalHeight - root.terminalFooterHeight - root.terminalMargin / 2
              width: root.terminalBodyWidth; height: root.terminalFooterHeight
              spacing: 8
              Repeater {
                model: [
                  { key: "Esc", value: "menu" },
                  { key: "Ctrl+C", value: "stop" },
                  { key: "Ctrl+Shift+C", value: "copy" },
                  { key: "Ctrl+V", value: "paste" },
                  { key: "Ctrl+Shift+Q", value: "hide" }
                ]
                delegate: Row {
                  id: shortcutCell
                  required property var modelData
                  spacing: 3
                  T { text: shortcutCell.modelData.key; color: root.accent; font.pixelSize: 9 }
                  T { text: shortcutCell.modelData.value; color: root.dim; font.pixelSize: 9 }
                }
              }
            }
          }
        }

        // ================= Launcher: the pill becomes a search field =================
        Item {
          id: launcherView
          anchors.fill: parent
          z: 25
          opacity: root.launcherOpen ? 1 : 0
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: Style.duration(130); easing.type: Easing.OutCubic } }

          Item {
            id: launcherHeader
            x: 0; y: 0; width: parent.width; height: 58

            IconBtn {
              id: launcherMenuBack
              anchors { left: parent.left; leftMargin: 14; verticalCenter: parent.verticalCenter }
              visible: root.launcherMenuCanGoBack()
              box: 30
              glyph: "󰁍"
              ink: root.dim
              tip: strings.t("launcher.menuBack")
              onHit: {
                root.backLauncherMenu()
                if (launcherInput) launcherInput.forceActiveFocus()
              }
            }

            G {
              id: launcherSearchGlyph
              anchors {
                left: parent.left
                leftMargin: 18
                verticalCenter: parent.verticalCenter
              }
              visible: !launcherMenuBack.visible
              text: root.launcherMenuView ? "󰍜" : "󰍉"
              color: root.launcherSearching ? root.accent : root.fg
              font.pixelSize: 20
            }

            Row {
              id: launcherActions
              anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
              spacing: 4

              IconBtn {
                visible: root.launcherQuery !== ""
                box: 26
                glyph: "󰅖"
                ink: root.dim
                tip: strings.t("launcher.clear")
                onHit: {
                  root.setLauncherQuery("")
                  if (launcherInput) launcherInput.forceActiveFocus()
                }
              }
              Rectangle {
                width: 36; height: 20; radius: 10
                color: launcherEsc.containsMouse ? root.chip : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06)
                T {
                  anchors.centerIn: parent
                  text: "esc"
                  font.pixelSize: 9
                  color: root.dim
                }
                MouseArea {
                  id: launcherEsc
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.closeLauncher()
                }
              }
            }

            TextInput {
              id: launcherInput
              anchors {
                left: launcherMenuBack.visible ? launcherMenuBack.right : launcherSearchGlyph.right
                leftMargin: launcherMenuBack.visible ? 8 : 13
                right: launcherActions.left; rightMargin: 8
                verticalCenter: parent.verticalCenter
              }
              height: 34
              verticalAlignment: TextInput.AlignVCenter
              color: root.fg
              selectionColor: root.accent
              selectedTextColor: "#000000"
              font.family: Style.font.family
              font.pixelSize: 17
              selectByMouse: true
              clip: true
              focus: root.launcherOpen
              onTextChanged: if (root.launcherQuery !== text) root.setLauncherQuery(text)
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) {
                  if (root.launcherQuery !== "") root.setLauncherQuery("")
                  else root.closeLauncher()
                  event.accepted = true
                }
                else if (event.key === Qt.Key_Down) { root.moveLauncher(1); event.accepted = true }
                else if (event.key === Qt.Key_Up) { root.moveLauncher(-1); event.accepted = true }
                else if (event.key === Qt.Key_PageDown) { root.moveLauncher(6); event.accepted = true }
                else if (event.key === Qt.Key_PageUp) { root.moveLauncher(-6); event.accepted = true }
                else if ((event.key === Qt.Key_Backspace || event.key === Qt.Key_Left)
                         && root.launcherQuery === "") {
                  root.backLauncherMenu()
                  event.accepted = true
                }
                else if (event.key === Qt.Key_Tab) {
                  root.moveLauncher((event.modifiers & Qt.ShiftModifier) ? -1 : 1)
                  event.accepted = true
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  root.activateLauncher()
                  event.accepted = true
                }
                if (event.key === Qt.Key_Alt) root.launcherMenuAltHeld = true
              }
              Keys.onReleased: function(event) {
                if (event.key === Qt.Key_Alt) root.launcherMenuAltHeld = false
              }
            }

            T {
              anchors.fill: launcherInput
              verticalAlignment: Text.AlignVCenter
              visible: !launcherInput.text && !launcherInput.preeditText
              text: root.launcherMenuView
                ? root.launcherMenuTitle() + "…"
                : strings.t("launcher.placeholder")
              color: root.dim
              font.pixelSize: 17
              elide: Text.ElideRight
            }
          }

          Rectangle {
            x: 16; y: 58; width: parent.width - 32; height: 1
            color: root.chip
          }

          ListView {
            id: launcherList
            x: 8; y: 62; width: parent.width - 16
            height: Math.max(0, parent.height - 62 - 30)
            model: root.launcherResults
            spacing: 2
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            currentIndex: root.launcherIndex

            delegate: Rectangle {
              id: launcherRow
              required property var modelData
              required property int index
              width: launcherList.width
              height: 42
              radius: 8
              opacity: launcherRow.modelData.disabled ? 0.46 : 1
              color: index === root.launcherIndex ? root.chip
                : (rowMouse.containsMouse ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.06) : "transparent")

              Rectangle {
                anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                width: 26; height: 26; radius: 7
                color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08)

                Image {
                  id: rowAppIcon
                  anchors.centerIn: parent
                  width: 18; height: 18
                  sourceSize: Qt.size(36, 36)
                  fillMode: Image.PreserveAspectFit
                  asynchronous: true
                  visible: String(source || "").length > 0 && status !== Image.Error
                  source: {
                    var row = launcherRow.modelData
                    var iconName = row.appIcon || (row.kind === "app" ? row.icon : "")
                    if (!iconName) return ""
                    var appLibrary = root.shell ? root.shell.appLibrary : null
                    if (appLibrary && typeof appLibrary.iconSource === "function")
                      return appLibrary.iconSource(iconName)
                    return Quickshell.iconPath(iconName, true)
                  }
                }
                Text {
                  anchors.centerIn: parent
                  visible: String(rowAppIcon.source || "").length === 0
                    || rowAppIcon.status === Image.Error
                  width: 36
                  height: parent.height
                  horizontalAlignment: Text.AlignHCenter
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: launcherRow.modelData.kind === "app" ? "󰀻"
                    : (launcherRow.modelData.glyph || "󰈔")
                  color: root.fg
                  // The selected menu font may not contain Nerd Font glyphs
                  // (for example OpenMono); per-entry iconFont can override.
                  font.family: launcherRow.modelData.iconFont || "JetBrainsMono Nerd Font"
                  font.pixelSize: 18
                }
              }

              Column {
                anchors {
                  left: parent.left; leftMargin: 44
                  right: root.launcherMenuView ? launcherChevron.left : launcherKind.left
                  rightMargin: 8
                  verticalCenter: parent.verticalCenter
                }
                spacing: 1
                T {
                  width: parent.width
                  text: launcherRow.modelData.title || ""
                  elide: Text.ElideRight
                  color: root.fg; font.pixelSize: 13; font.bold: true
                }
                T {
                  width: parent.width
                  text: launcherRow.modelData.subtitle || ""
                  elide: Text.ElideRight
                  font.pixelSize: 10
                }
              }

              T {
                id: launcherKind
                anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                visible: !root.launcherMenuView
                text: launcherRow.modelData.kind === "app" ? strings.t("launcher.application")
                  : launcherRow.modelData.kind === "command" ? strings.t("launcher.omarchy")
                  : (launcherRow.modelData.kind === "menu-entry" || launcherRow.modelData.kind === "menu-row"
                    || launcherRow.modelData.kind === "menu-app" || launcherRow.modelData.kind === "menu-root"
                    || launcherRow.modelData.kind === "menu-info")
                    ? strings.t("launcher.omarchyMenuType")
                  : launcherRow.modelData.kind === "menu-back" ? strings.t("launcher.menuBack")
                  : launcherRow.modelData.kind === "folder" ? strings.t("launcher.folder")
                  : launcherRow.modelData.kind === "file" ? strings.t("launcher.file")
                  : strings.t("launcher.web")
                font.pixelSize: 9
              }

              G {
                id: launcherChevron
                anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                visible: root.launcherMenuView && Number(launcherRow.modelData.childCount || 0) > 0
                text: "›"
                color: index === root.launcherIndex ? root.fg : root.dim
                font.pixelSize: 19
              }

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                enabled: !launcherRow.modelData.disabled && launcherRow.modelData.kind !== "menu-info"
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.launcherIndex = launcherRow.index
                onClicked: root.activateLauncherResult(launcherRow.modelData)
              }
            }
          }

          T {
            anchors.centerIn: launcherList
            visible: root.launcherResults.length === 0
            text: strings.t("launcher.noResults")
            font.pixelSize: 12
          }

          Item {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: 18; rightMargin: 18; bottomMargin: 8 }
            height: 20
            T {
              anchors.verticalCenter: parent.verticalCenter
              text: root.launcherMenuView
                ? strings.t("launcher.menuHint")
                : strings.t("launcher.hint")
              font.pixelSize: 10
            }
            T {
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              text: root.launcherSearching ? strings.t("launcher.searching")
                : strings.t("launcher.results").arg(root.launcherResults.length)
              font.pixelSize: 10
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
      Behavior on opacity { NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic } }
      width: tipLabel.implicitWidth + 20
      height: tipLabel.implicitHeight + 10
      radius: height / 2
      color: root.bodyColor
      border.width: 1
      border.color: root.chip
      x: Math.max(4, Math.min(win.width - width - 4, root.tipCx - width / 2))
      y: pill.y + pill.height + 6
      T {
        id: tipLabel
        anchors.centerIn: parent
        text: root.tipText
        color: root.fg; font.pixelSize: 11
      }
    }
  }
}
