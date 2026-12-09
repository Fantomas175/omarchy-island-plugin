// Launcher helpers: application ranking, web-address detection and file
// search output parsing. Kept pure (no QML) so node can test them.

var SCHEME = /^[a-z][a-z0-9+.-]*:\/\//i
// A short common-TLD list keeps a typed file name such as "README.md" a file
// rather than turning every dotted word into a web address.
var COMMON_TLDS = {
  com: 1, org: 1, net: 1, io: 1, dev: 1, app: 1, ai: 1, co: 1, me: 1,
  tv: 1, gg: 1, sh: 1, so: 1, xyz: 1, info: 1, biz: 1, edu: 1, gov: 1,
  us: 1, uk: 1, de: 1, fr: 1, ca: 1, au: 1, jp: 1, in: 1, nl: 1, se: 1,
  no: 1, es: 1, it: 1, ru: 1, br: 1, cn: 1, ch: 1, at: 1, be: 1, dk: 1,
  fi: 1, ie: 1, nz: 1, pl: 1, pt: 1, za: 1
}

function text(value) {
  return String(value === undefined || value === null ? "" : value)
}

function normalize(value) {
  return text(value).toLowerCase()
}

function queryHasWord(query, word) {
  var words = normalize(query).replace(/^omarchy\s+/, "").trim().split(/\s+/)
  return words.indexOf(normalize(word)) >= 0
}

// Install commands often open gum/fzf prompts or need a terminal for sudo.
// Run every catalog route containing the `install` action through Omarchy's
// default-terminal helper; leave ordinary commands detached as before.
function commandArgv(command) {
  var route = text(command && command.route).trim().replace(/^omarchy\s+/, "")
  if (!route) return []
  var words = route.split(/\s+/)
  var argv = ["omarchy"].concat(words)
  if (words.indexOf("install") >= 0) argv.unshift("omarchy-launch-tui")
  return argv
}

function keywordsText(entry) {
  try {
    if (entry && entry.keywords && typeof entry.keywords.join === "function")
      return entry.keywords.join(" ")
  } catch (e) {
    // A live QML list can be mid-change; an empty keyword set is fine.
  }
  return ""
}

function appSearchText(entry) {
  if (!entry) return ""
  return [entry.name, entry.genericName, entry.comment, keywordsText(entry), entry.id]
    .join(" ").toLowerCase()
}

// "Firefox Developer" -> f d, so "ff" or "fd" can find it.
function acronym(entry) {
  var source = text(entry && entry.name)
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/[._:/\\-]+/g, " ")
  var parts = source.split(/[^A-Za-z0-9]+/)
  var out = ""
  for (var i = 0; i < parts.length; i++)
    if (parts[i]) out += parts[i].charAt(0).toLowerCase()
  return out
}

function termMatches(entry, term) {
  if (!term) return true
  var name = normalize(entry && entry.name)
  var id = normalize(entry && entry.id)
  var haystack = appSearchText(entry)
  if (name.indexOf(term) >= 0) return true
  if (id.indexOf(term) >= 0) return true
  if (haystack.indexOf(term) >= 0) return true
  return term.length <= 5 && acronym(entry).indexOf(term) >= 0
}

function appScore(entry, query) {
  var q = normalize(query).trim()
  if (!q) return 1
  var terms = q.split(/\s+/)
  for (var i = 0; i < terms.length; i++)
    if (terms[i] && !termMatches(entry, terms[i])) return -1

  var name = normalize(entry && entry.name)
  var id = normalize(entry && entry.id)
  var haystack = appSearchText(entry)
  if (name === q) return 10000
  if (name.indexOf(q) === 0) return 9000 - name.length
  if (name.indexOf(q) > 0) return 8000 - name.indexOf(q) * 10 - name.length
  if (id.indexOf(q) === 0) return 7600 - id.length
  if (haystack.indexOf(q) >= 0) return 6000 - haystack.indexOf(q)
  var short = acronym(entry)
  var at = short.indexOf(q)
  if (at === 0) return 5000 - short.length
  if (at > 0) return 4600 - at * 10
  return 4000 - name.length
}

// Returns the matching entries, best first. Hidden entries and entries with
// no name are never offered. Accepts any array-like, because
// DesktopEntries.applications.values is a QML sequence, not a JS Array.
function rankApps(values, query, limit, isHidden) {
  var rows = []
  var list = values && typeof values.length === "number" ? values : []
  for (var i = 0; i < list.length; i++) {
    var entry = list[i]
    if (!entry || entry.noDisplay || (typeof isHidden === "function" && isHidden(entry))) continue
    var name = text(entry.name)
    if (!name) continue
    var score = appScore(entry, query)
    if (score < 0) continue
    rows.push({ entry: entry, score: score, key: name.toLowerCase() })
  }
  rows.sort(function(a, b) {
    if (a.score !== b.score) return b.score - a.score
    if (a.key < b.key) return -1
    if (a.key > b.key) return 1
    return 0
  })
  var max = Math.max(0, Number(limit) || 0)
  var out = []
  for (var j = 0; j < rows.length && j < max; j++) out.push(rows[j].entry)
  return out
}

// Omarchy's own command center publishes this JSON catalog. Keep its names and
// summaries searchable without baking a version-specific command list here.
function rankCommands(values, query, limit) {
  var rows = []
  var list = values && typeof values.length === "number" ? values : []
  var q = normalize(query).trim()
  if (!q) return rows
  var terms = q.replace(/^omarchy\s+/, "").split(/\s+/)
  for (var i = 0; i < list.length; i++) {
    var command = list[i]
    // The launcher runs catalog routes as-is and does not prompt for their
    // arguments. Don't offer entries that require arguments but cannot work
    // when selected (e.g. `omarchy install app <name> <packages>`).
    if (!command || command.hidden || !command.route || /<[^>]+>/.test(text(command.args))) continue
    var route = text(command.route)
    var searchText = normalize([route.replace(/^omarchy\s+/, ""), command.summary, command.args].join(" "))
    var matches = true
    for (var j = 0; j < terms.length; j++) {
      if (terms[j] && searchText.indexOf(terms[j]) < 0) { matches = false; break }
    }
    if (!matches) continue
    var routeText = normalize(route)
    var score = routeText === q || routeText === "omarchy " + q ? 10000
      : (routeText.indexOf("omarchy " + terms[0]) === 0 ? 8000 - routeText.length : 5000 - searchText.indexOf(terms[0]))
    rows.push({ command: command, score: score, key: routeText })
  }
  rows.sort(function(a, b) {
    if (a.score !== b.score) return b.score - a.score
    if (a.key < b.key) return -1
    if (a.key > b.key) return 1
    return 0
  })
  var max = Math.max(0, Number(limit) || 0)
  var out = []
  for (var k = 0; k < rows.length && k < max; k++) out.push(rows[k].command)
  return out
}

// Omarchy's menu is published as JSONC. Keep its hierarchy live rather than
// duplicating a version-specific list of menu actions in the Island launcher.
// True for explicit schemes, localhost, www.* and ordinary domains whose TLD
// is common enough to recognise. Everything else is a web search.
function isUrl(value) {
  var q = text(value).trim()
  if (!q || /\s/.test(q)) return false
  if (SCHEME.test(q)) return true
  if (/^localhost(?::\d+)?(?:[\/?#].*)?$/i.test(q)) return true
  if (/^www\./i.test(q)) return true

  var host = q.replace(/^[a-z][a-z0-9+.-]*:\/\//i, "").split(/[\/?#]/)[0]
  host = host.replace(/:\d+$/, "")
  var labels = host.split(".")
  if (labels.length < 2) return false
  var tld = labels[labels.length - 1].toLowerCase()
  if (COMMON_TLDS[tld]) return true
  // A path after a domain is an address even when the TLD is unfamiliar.
  return q.replace(/^[a-z][a-z0-9+.-]*:\/\//i, "").indexOf("/") > 0
}

function normalizeUrl(value) {
  var q = text(value).trim()
  if (!q) return ""
  return SCHEME.test(q) ? q : "https://" + q
}

function searchUrl(value) {
  return "https://duckduckgo.com/?q=" + encodeURIComponent(text(value).trim())
}

function displayPath(value, home) {
  var path = text(value)
  var base = text(home).replace(/\/+$/, "")
  if (base && (path === base || path.indexOf(base + "/") === 0)) path = "~" + path.slice(base.length)
  return path
}

function basename(value) {
  var path = text(value).replace(/\/+$/, "")
  if (path === "") return "/"
  var at = path.lastIndexOf("/")
  return at >= 0 ? path.slice(at + 1) : path
}

function dirname(value) {
  var path = text(value).replace(/\/+$/, "")
  var at = path.lastIndexOf("/")
  if (at < 0) return ""
  if (at === 0) return "/"
  return path.slice(0, at)
}

// search.sh prints one "d\t/path" or "f\t/path" line per hit.
function parseFileRows(raw, home) {
  var out = []
  var seen = {}
  var lines = text(raw).split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line) continue
    var tab = line.indexOf("\t")
    if (tab <= 0) continue
    var type = line.slice(0, tab)
    var path = line.slice(tab + 1)
    if ((type !== "d" && type !== "f") || !path || seen[path]) continue
    seen[path] = true
    out.push({
      type: type,
      path: path,
      title: basename(path),
      subtitle: displayPath(dirname(path), home),
      isDir: type === "d"
    })
  }
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    appScore: appScore,
    acronym: acronym,
    queryHasWord: queryHasWord,
    commandArgv: commandArgv,
    rankApps: rankApps,
    rankCommands: rankCommands,
    isUrl: isUrl,
    normalizeUrl: normalizeUrl,
    searchUrl: searchUrl,
    displayPath: displayPath,
    basename: basename,
    dirname: dirname,
    parseFileRows: parseFileRows
  }
}
