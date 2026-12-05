function parseStatus(raw) {
  var result = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var split = lines[i].indexOf("\t")
    if (split < 0) continue
    var key = lines[i].slice(0, split).trim()
    var value = lines[i].slice(split + 1).trim()
    if (key && value) result[key] = value
  }
  return result
}

function usageSummary(hours, nowSeconds) {
  var current = nowSeconds - nowSeconds % 3600
  var columns = []
  var screen = 0
  var used = 0
  for (var i = 23; i >= 0; i--) {
    var start = current - i * 3600
    var hour = hours && hours[String(start)] ? hours[String(start)] : {}
    if (!hour || typeof hour !== "object" || Array.isArray(hour)) hour = {}
    var level = Number(hour.level)
    var validLevel = isFinite(level) && level >= 0 && level <= 100
    var screenSeconds = Number(hour.screen)
    var usedPercent = Number(hour.used)
    var column = {
      start: start,
      level: validLevel ? level : -1,
      screen: isFinite(screenSeconds) ? Math.max(0, Math.min(3600, screenSeconds)) : 0,
      used: isFinite(usedPercent) ? Math.max(0, Math.min(1000, usedPercent)) : 0
    }
    screen += column.screen
    used += column.used
    columns.push(column)
  }
  return { columns: columns, screen: screen, used: used }
}

function parseProfiles(raw) {
  var result = []
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    // `powerprofilesctl list` indents each profile's driver under it, e.g.
    // "    PlatformDriver:\tplaceholder". Only the unindented and two-space
    // profile lines are profiles.
    var match = lines[i].match(/^(?: {0,2}\*? ?)([A-Za-z0-9_-]+):/)
    if (match && result.indexOf(match[1]) < 0) result.push(match[1])
  }
  return result
}

function safeIconName(value) {
  var name = String(value || "")
  return /^[A-Za-z0-9_.-]{1,128}$/.test(name) ? name : ""
}

function notificationText(value, limit) {
  var text = String(value || "").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "")
  var maxLength = Math.max(0, Math.min(2048, Number(limit) || 512))
  return text.slice(0, maxLength)
}

function notificationActions(rawActions) {
  var actions = []
  var pairs = Array.isArray(rawActions) ? rawActions : []
  for (var i = 0; i + 1 < pairs.length && actions.length < 4; i += 2) {
    var actionId = String(pairs[i] || "")
    var label = String(pairs[i + 1] || "")
    if (actionId.toLowerCase() === "default" || actionId.toLowerCase() === "settings"
        || label.toLowerCase() === "settings") continue
    actions.push({
      label: notificationText(label || actionId || "Action", 80),
      index: actions.length + 1
    })
  }
  return actions
}

function localizeReading(raw, formatNumber) {
  var format = typeof formatNumber === "function" ? formatNumber : function(value) { return String(value) }
  return String(raw === undefined || raw === null ? "" : raw).replace(/\d+(?:\.\d+)?/g, function(value) {
    var dot = value.indexOf(".")
    return format(Number(value), dot < 0 ? undefined : value.length - dot - 1)
  })
}

if (typeof module !== "undefined") {
  module.exports = {
    parseStatus: parseStatus,
    usageSummary: usageSummary,
    parseProfiles: parseProfiles,
    safeIconName: safeIconName,
    notificationText: notificationText,
    notificationActions: notificationActions,
    localizeReading: localizeReading
  }
}
