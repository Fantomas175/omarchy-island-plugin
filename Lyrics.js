// Pure helpers for the lyrics page: turning MPRIS metadata into a usable
// query, choosing between LRCLIB candidates, parsing LRC timestamps, working
// out which line the song is on, and bounding a fetched record before the
// island touches it.
//
// The LRC parsing, metadata cleaning and candidate scoring are adapted from
// the crmne.lyrics plugin's Model.js (MIT, Copyright (c) 2026 Carmine
// Paolino), reshaped for a single-card island: plain functions, no state, and
// hard caps on everything that came off the network.

// Junk MPRIS metadata carries that a lyrics database does not.
var BRACKETED_NOISE = /\s*[([][^)\]]*\b(remaster(ed)?|remix|live|acoustic|version|edit|mix|mono|stereo|deluxe|bonus|expanded|explicit|anniversary|feat\.?|featuring|with)\b[^)\]]*[)\]]/gi
var TRAILING_NOISE = /\s+-\s+.*\b(remaster(ed)?|radio edit|single version|album version|live|mono|stereo|re-?recorded|\d{4}\s+version)\b.*$/i
var FEATURING = /\s+[-(]?\s*\b(feat|ft|featuring)\b\.?\s+.*$/i

// Invisible characters that carry no meaning: a zero-width space, the word
// joiner, the invisible maths operators browsers like to prefix onto a title,
// and a byte order mark. The zero-width joiner and non-joiner are left alone:
// they are load-bearing in emoji sequences and several scripts.
var DISPOSABLE = /[\u200b\u2060-\u2064\ufeff]/g

function cleanTitle(title) {
  var cleaned = String(title || "").replace(DISPOSABLE, "")
    .replace(BRACKETED_NOISE, "")
    .replace(TRAILING_NOISE, "")
    .replace(FEATURING, "")
    .trim()
  return cleaned || String(title || "").trim()
}

// Players report collaborations in ways a database does not file them, and
// LRCLIB itself sometimes stores "TOOL;Tool" for a single artist.
function cleanArtist(artist) {
  var cleaned = String(artist || "").replace(DISPOSABLE, "").replace(FEATURING, "").split(";")[0].trim()
  return cleaned || String(artist || "").trim()
}

function normalize(value) {
  return String(value || "")
    .toLowerCase()
    .normalize("NFD").replace(/[\u0300-\u036f]/g, "")
    .replace(/['’`]/g, "")
    .replace(/&/g, " and ")
    .replace(/[^a-z0-9]+/g, " ")
    .trim()
}

function looseMatch(left, right) {
  var a = normalize(left)
  var b = normalize(right)
  if (!a || !b) return false
  return a === b || a.indexOf(b) !== -1 || b.indexOf(a) !== -1
}

// LRCLIB holds several uploads of the same title -- different masters, live
// takes, whole different songs -- so the track length is the strongest signal
// available. A couple of seconds' drift is normal; a minute means it is not
// the recording being played.
function scoreCandidate(candidate, artist, title, duration) {
  if (!candidate) return -1
  if (!looseMatch(candidate.trackName, cleanTitle(title))) return -1
  var score = 0
  if (looseMatch(candidate.artistName, cleanArtist(artist))) score += 1000
  if (duration > 0 && candidate.duration > 0) {
    var drift = Math.abs(Number(candidate.duration) - Number(duration))
    if (drift > 30) return -1
    score += (30 - drift) * 10
  }
  // Timestamps are the point of the page, so a synced upload wins a tie.
  if (candidate.syncedLyrics) score += 200
  else if (candidate.plainLyrics) score += 50
  return score
}

function pickCandidate(results, artist, title, duration) {
  var best = null
  var bestScore = -1
  var list = Array.isArray(results) ? results : []
  for (var i = 0; i < list.length && i < 20; i++) {
    var score = scoreCandidate(list[i], artist, title, duration)
    if (score > bestScore) {
      best = list[i]
      bestScore = score
    }
  }
  return bestScore < 0 ? null : best
}

// --- LRC ------------------------------------------------------------------

// `[mm:ss.cc]` with optional hundredths, and a line may carry several stamps
// when the same words repeat. Metadata tags such as [ar:] or [length:] do not
// match the digits and are skipped.
var TIMESTAMP = /\[(\d+):(\d+)(?:[.:](\d+))?\]/g

function parseSynced(text) {
  var source = String(text || "").replace(/\r\n/g, "\n").split("\n")
  var lines = []
  for (var i = 0; i < source.length; i++) {
    var raw = source[i]
    var times = []
    var cursor = 0
    var match
    TIMESTAMP.lastIndex = 0
    while ((match = TIMESTAMP.exec(raw)) !== null) {
      // Only stamps at the head of the line count; anything later is lyrics.
      if (match.index !== cursor) break
      cursor = TIMESTAMP.lastIndex
      var fraction = match[3] ? Number("0." + match[3]) : 0
      times.push(Number(match[1]) * 60 + Number(match[2]) + fraction)
    }
    if (!times.length) continue
    var body = raw.slice(cursor).trim().slice(0, 200)
    for (var t = 0; t < times.length; t++) {
      lines.push({ time: times[t], text: body })
    }
  }
  lines.sort(function (a, b) { return a.time - b.time })
  return lines
}

// Index of the line the song is on, or -1 before the first one starts. Binary
// search because this runs on a timer while the track plays.
function activeLine(lines, position) {
  var list = lines || []
  var at = Number(position) || 0
  var low = 0
  var high = list.length - 1
  var found = -1
  while (low <= high) {
    var mid = (low + high) >> 1
    if (list[mid].time <= at) {
      found = mid
      low = mid + 1
    } else {
      high = mid - 1
    }
  }
  return found
}

// --- shaping a network response --------------------------------------------

// Bounds a raw LRCLIB record into what the island shows: parsed synced lines
// when there are any, the plain text when there are not, and an "empty" mark
// when there is nothing at all. Everything is size-capped before parsing.
function build(record, key) {
  if (!record) return { lines: [], plain: "", instrumental: false, empty: true, for: key }
  var synced = String(record.syncedLyrics || "")
  var plain = String(record.plainLyrics || "")
  if (synced.length > 100000) synced = synced.slice(0, 100000)
  if (plain.length > 20000) plain = plain.slice(0, 20000)
  var lines = synced ? parseSynced(synced) : []
  if (lines.length > 300) lines = lines.slice(0, 300)
  var instrumental = record.instrumental === true
  return {
    lines: lines,
    plain: lines.length ? "" : plain,
    instrumental: instrumental,
    empty: !lines.length && !plain && !instrumental,
    for: key
  }
}

// A raw record is only adopted when LRCLIB's documented fields are the types
// it claims to be; anything else is treated as no record.
function isRecord(value) {
  if (!value || typeof value !== "object") return false
  return (typeof value.syncedLyrics === "string" && value.syncedLyrics !== "")
    || (typeof value.plainLyrics === "string" && value.plainLyrics !== "")
    || value.instrumental === true
}

if (typeof module !== "undefined") {
  module.exports = {
    cleanTitle: cleanTitle,
    cleanArtist: cleanArtist,
    looseMatch: looseMatch,
    pickCandidate: pickCandidate,
    parseSynced: parseSynced,
    activeLine: activeLine,
    build: build,
    isRecord: isRecord
  }
}
