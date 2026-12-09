// Keeping this plugin's settings across a disable/re-enable. Omarchy drops a
// plugin's shell.json entry when it is disabled (PluginRegistry.setEnabled
// splices it out of plugins[]), so a re-enabled plugin comes back with a bare
// { id } entry: lyrics, weather, clocks and opacity are all gone. The island
// caches the last values it saw in its own state file and writes them back
// once the entry returns. Kept pure so it can be tested with node.

function isRecord(value) {
  return !!value && typeof value === "object" && !Array.isArray(value)
}

// Settings are the entry's keys without the id, which is never a setting.
function copy(value) {
  var out = {}
  if (!isRecord(value)) return out
  for (var key in value) {
    if (key === "id") continue
    out[key] = value[key]
  }
  return out
}

function equal(a, b) {
  return JSON.stringify(a) === JSON.stringify(b)
}

// Live lyrics are on unless the entry explicitly turns them off. A new install
// and a bare entry left by a disable/re-enable both default to the fourth card.
function lyricsEnabled(value) {
  return !(isRecord(value) && value.lyrics === false)
}

// fill(entry, saved) returns:
//   settings: what the island should use now. The entry's own keys win, so an
//             explicit "lyrics": false still turns lyrics off; keys the entry
//             lost are filled from the cache.
//   cache:    the cache with every key the entry explicitly carries, so edits
//             made by hand are remembered too.
//   missing:  the keys the entry is missing and the cache supplied, to write
//             back to shell.json; null when nothing was lost.
//
// A null entry means the plugin is disabled or not in shell.json: settings is
// empty, the cache is left alone for the next enable, and nothing is restored.
function fill(entry, saved) {
  var cache = copy(saved)
  var settings = copy(entry)
  var missing = null

  if (!isRecord(entry)) return { settings: settings, cache: cache, missing: missing }

  for (var key in settings) {
    if (!equal(cache[key], settings[key])) cache[key] = settings[key]
  }
  for (var cached in cache) {
    if (Object.prototype.hasOwnProperty.call(settings, cached)) continue
    settings[cached] = cache[cached]
    if (!missing) missing = {}
    missing[cached] = cache[cached]
  }

  return { settings: settings, cache: cache, missing: missing }
}

module.exports = { isRecord: isRecord, copy: copy, equal: equal, fill: fill, lyricsEnabled: lyricsEnabled }
