// Pure helpers behind the island's weather, world-clock and AI-usage menus.
// Kept free of QML so node can test the parsing and formatting directly.

var DAY_LABELS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

function number(value) {
  var n = parseFloat(String(value))
  return isFinite(n) ? n : null
}

function clamp01(value) {
  var n = number(value)
  if (n === null) return 0
  return Math.max(0, Math.min(1, n))
}

// ---------------------------------------------------------------- weather

// wttr.in code -> Nerd Font glyph. Mirrors Omarchy's own weather panel so the
// island and the stock widget read the same.
function weatherGlyph(code, night) {
  var c = parseInt(String(code || "0"), 10)
  switch (c) {
    case 113: return night ? "\ue32b" : "\ue30d"
    case 116: return night ? "\ue32e" : "\ue302"
    case 119: case 122: return "\ue33d"
    case 143: case 248: case 260: return night ? "\ue346" : "\ue313"
    case 176: case 263: case 353: return night ? "\ue333" : "\ue308"
    case 179: case 227: case 230: case 323: case 326: case 368: return night ? "\ue327" : "\ue30a"
    case 182: case 185: case 281: case 284: case 311: case 314:
    case 317: case 320: case 350: case 362: case 365: case 374: case 377: return "\ue3ad"
    case 200: case 386: case 389: case 392: case 395: return "\ue31d"
    case 266: case 293: case 296: case 299: case 302: case 305: case 308: case 356: case 359: return "\ue318"
    case 329: case 332: case 335: case 338: case 371: return "\ue31a"
    default: return "\ue33d"
  }
}

var CONDITIONS = {
  113: "Clear", 116: "Partly cloudy", 119: "Cloudy", 122: "Overcast",
  143: "Mist", 248: "Fog", 260: "Freezing fog",
  176: "Patchy rain", 263: "Patchy drizzle", 266: "Drizzle", 293: "Light rain",
  296: "Rain", 299: "Heavy rain", 302: "Moderate rain", 305: "Heavy rain",
  308: "Torrential rain", 353: "Light showers", 356: "Showers", 359: "Heavy showers",
  179: "Patchy snow", 227: "Blowing snow", 230: "Blizzard", 323: "Patchy snow",
  326: "Light snow", 329: "Patchy snow", 332: "Moderate snow", 335: "Heavy snow",
  338: "Heavy snow", 368: "Patchy sleet", 371: "Heavy sleet",
  182: "Patchy sleet", 185: "Freezing drizzle", 281: "Freezing drizzle",
  284: "Freezing drizzle", 311: "Freezing rain", 314: "Freezing rain",
  317: "Sleet", 320: "Sleet", 350: "Ice pellets", 362: "Sleet showers",
  365: "Sleet showers", 374: "Ice pellets", 377: "Ice pellets",
  200: "Thunderstorm", 386: "Thunderstorm", 389: "Heavy thunderstorm",
  392: "Thunder snow", 395: "Heavy thunder snow"
}

function weatherCondition(code, fallback) {
  var c = parseInt(String(code || "0"), 10)
  return CONDITIONS[c] || fallback || "Weather"
}

function normalizedUnit(value) {
  return String(value || "").replace(/^\s+|\s+$/g, "").toLowerCase()
}

function localeUsesImperial(localeName) {
  var name = String(localeName || "").replace(".", "_")
  return /^[a-z]{2,3}[_-](US|LR|MM)($|[_.-])/i.test(name) || /^my($|[_.-])/i.test(name)
}

function countryUsesImperial(countryName) {
  var country = String(countryName || "")
    .replace(/^\s+|\s+$/g, "")
    .replace(/[._-]+/g, " ")
    .toLowerCase()
  if (country === "" ) return null
  if (country === "us" || country === "usa" || country === "united states" || country === "united states of america") return true
  if (country === "liberia" || country === "lr" || country === "myanmar" || country === "mm" || country === "burma") return true
  return false
}

// Fahrenheit for the countries that use it, otherwise metric. An empty locale
// means "metric", which is also wttr's default. An explicit `unit` of
// "imperial" or "metric" wins over everything.
function useImperial(localeName, countryName, unitOverride) {
  var unit = normalizedUnit(unitOverride)
  if (unit === "imperial") return true
  if (unit === "metric") return false
  var byCountry = countryUsesImperial(countryName)
  if (byCountry !== null) return byCountry
  return localeUsesImperial(localeName)
}

function dayLabel(date) {
  var d = new Date(String(date) + "T12:00:00")
  return isNaN(d.getTime()) ? String(date || "") : DAY_LABELS[d.getDay()]
}

function tempText(celsius, fahrenheit, imperial) {
  var n = imperial ? number(fahrenheit) : number(celsius)
  return n === null ? "" : Math.round(n) + "°"
}

function displayTemp(celsius, fahrenheit, imperial) {
  var n = imperial ? number(fahrenheit) : number(celsius)
  if (n === null) return ""
  var rounded = Math.round(n)
  return (rounded > 0 ? "+" : "") + rounded + "°" + (imperial ? "F" : "C")
}

// Omarchy's weather widget writes its configured place to a small JSON file.
// Prefer exact coordinates, then a named place, then wttr.in's own lookup.
function weatherLocationQuery(raw) {
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { return "" }
  if (!data || typeof data !== "object") return ""

  var latitude = parseFloat(String(data.latitude))
  var longitude = parseFloat(String(data.longitude))
  var hasCoordinates = !isNaN(latitude) && !isNaN(longitude)
    && Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180
  if (hasCoordinates) return latitude + "," + longitude

  var name = typeof data.name === "string" ? data.name.replace(/^\s+|\s+$/g, "") : ""
  return name === "" ? "" : encodeURIComponent(name)
}

function weatherCountry(raw) {
  try {
    var data = JSON.parse(String(raw || ""))
    return data && typeof data.country === "string" ? data.country : ""
  } catch (e) { return "" }
}

function weatherReportCountry(raw) {
  try {
    var data = JSON.parse(String(raw || ""))
    var area = data && data.nearest_area && data.nearest_area[0]
    if (!area) return ""
    if (area.country && area.country[0]) return String(area.country[0].value || "")
    return typeof area.country === "string" ? area.country : ""
  } catch (e) { return "" }
}

// wttr.in's j1 report: one request carries the current conditions, the place
// and the next days, so the island does not have to geolocate first.
function parseWttrReport(raw, imperial, nowMs) {
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { return null }
  var current = data && data.current_condition && data.current_condition[0]
  if (!current) return null

  var area = data.nearest_area && data.nearest_area[0]
  var location = ""
  if (area) {
    if (area.areaName && area.areaName[0]) location = String(area.areaName[0].value || "")
    else if (area.region && area.region[0]) location = String(area.region[0].value || "")
  }

  var code = String(current.weatherCode || "113")
  var desc = current.weatherDesc && current.weatherDesc[0]
    ? String(current.weatherDesc[0].value || "") : ""
  var wind = number(current.windspeedKmph)
  var precip = number(current.precipMM)
  var precipInches = number(current.precipInches)

  var days = []
  var weather = Array.isArray(data.weather) ? data.weather : []
  for (var i = 0; i < weather.length && days.length < 3; i++) {
    var day = weather[i] || {}
    var hourly = day.hourly && day.hourly.length ? (day.hourly[4] || day.hourly[0]) : null
    days.push({
      date: String(day.date || ""),
      label: dayLabel(day.date),
      glyph: weatherGlyph(hourly ? hourly.weatherCode : day.weatherCode, false),
      high: tempText(day.maxtempC, day.maxtempF, imperial),
      low: tempText(day.mintempC, day.mintempF, imperial)
    })
  }

  return {
    location: location,
    condition: desc || weatherCondition(code, ""),
    glyph: weatherGlyph(code, false),
    temp: displayTemp(current.temp_C, current.temp_F, imperial),
    feels: displayTemp(current.FeelsLikeC, current.FeelsLikeF, imperial),
    humidity: current.humidity === undefined || current.humidity === null || current.humidity === "" ? "" : String(current.humidity) + "%",
    wind: wind === null ? "" : (imperial
      ? Math.round(wind * 0.621371) + " mph"
      : Math.round(wind) + " km/h"),
    precip: imperial
      ? (precipInches === null ? "" : String(precipInches.toFixed(2)) + " in")
      : (precip === null ? "" : String(precip.toFixed(1)) + " mm"),
    days: days,
    updatedAt: Number(nowMs) || 0
  }
}

// ------------------------------------------------------------- AI usage

function trimDecimal(value) {
  return String(Math.round(value * 10) / 10)
}

function formatTokens(value) {
  var n = number(value)
  if (n === null || n <= 0) return "0"
  if (n >= 1e9) return trimDecimal(n / 1e9) + "B"
  if (n >= 1e6) return trimDecimal(n / 1e6) + "M"
  if (n >= 1e3) return trimDecimal(n / 1e3) + "K"
  return String(Math.round(n))
}

function formatMoney(value, currency) {
  var n = number(value)
  if (n === null) return ""
  var code = String(currency || "USD").toUpperCase()
  var symbol = code === "USD" ? "$" : (code === "EUR" ? "€" : (code === "GBP" ? "£" : ""))
  return symbol === "" ? n.toFixed(2) + " " + code : symbol + n.toFixed(2)
}

function balanceValue(raw) {
  if (!raw || typeof raw !== "object") return null
  var remaining = number(raw.remaining)
  if (remaining === null || remaining < 0) return null
  return { remaining: remaining, currency: String(raw.currency || "USD") }
}

function spendValue(raw) {
  if (!raw || typeof raw !== "object") return null
  var amount = number(raw.amount)
  if (amount === null || amount < 0) return null
  return { amount: amount, currency: String(raw.currency || "USD") }
}

function readLimits(record) {
  var out = []
  function add(list) {
    if (!Array.isArray(list)) return
    for (var i = 0; i < list.length; i++) {
      var entry = list[i]
      if (!entry) continue
      var percent = number(entry.percent)
      if (percent === null || percent < 0) continue
      out.push({
        label: String(entry.title || entry.label || "Limit"),
        percent: clamp01(percent),
        resetsAt: String(entry.resetsAt || "")
      })
    }
  }
  add(record.limits)
  if (out.length === 0 && Array.isArray(record.accounts))
    for (var j = 0; j < record.accounts.length; j++)
      if (record.accounts[j]) add(record.accounts[j].limits)
  return out
}

// One row per provider record. The stock panel's collector already writes
// these records to the usage directory; the island only has to read them.
function parseAgents(raw) {
  var list = null
  try { list = JSON.parse(String(raw || "[]")) } catch (e) { return [] }
  if (!Array.isArray(list)) list = [list]

  var rows = []
  for (var i = 0; i < list.length; i++) {
    var record = list[i]
    if (!record || typeof record !== "object") continue

    var limits = readLimits(record)
    var today = number(record.todayTotalTokens) || 0
    var balance = balanceValue(record.balance)
    var spend = spendValue(record.spend)
    var status = String(record.usageStatusText || "")
    var tier = String(record.tierLabel || "")
    var hasData = today > 0
      || (number(record.totalPrompts) || 0) > 0
      || (number(record.totalSessions) || 0) > 0
      || (number(record.activeDays) || 0) > 0
      || limits.length > 0 || !!balance || !!spend
      || (record.ready === true && tier !== "") || status !== ""
    if (!hasData) continue

    var limitPercent = -1
    var limitLabel = ""
    var limitResetAt = ""
    for (var j = 0; j < limits.length; j++)
      if (limits[j].percent > limitPercent) {
        limitPercent = limits[j].percent
        limitLabel = limits[j].label
        limitResetAt = limits[j].resetsAt
      }

    rows.push({
      id: String(record.id || ""),
      name: String(record.name || record.id || ""),
      tier: tier,
      status: status,
      today: today,
      todayText: formatTokens(today),
      limits: limits,
      limitPercent: limitPercent,
      limitLabel: limitLabel,
      limitResetAt: limitResetAt,
      balance: balance,
      balanceText: balance ? formatMoney(balance.remaining, balance.currency) : "",
      spend: spend,
      spendText: spend ? formatMoney(spend.amount, spend.currency) : ""
    })
  }

  rows.sort(function(a, b) {
    if (b.limitPercent !== a.limitPercent) return b.limitPercent - a.limitPercent
    if (b.today !== a.today) return b.today - a.today
    return String(a.name).localeCompare(String(b.name))
  })
  return rows
}

// "resets in 2d 3h" style countdown; empty when no reset time is known.
function formatResetAt(value, nowMs) {
  var reset = new Date(String(value || "")).getTime()
  if (!isFinite(reset)) return ""
  var now = number(nowMs)
  if (now === null) now = Date.now()
  var diff = reset - now
  if (diff <= 0) return "resets now"
  var minutes = Math.floor(diff / 60000)
  var hours = Math.floor(minutes / 60)
  var days = Math.floor(hours / 24)
  if (days > 0) return "resets in " + days + "d" + (hours % 24 > 0 ? " " + (hours % 24) + "h" : "")
  if (hours > 0) return "resets in " + hours + "h" + (minutes % 60 > 0 ? " " + (minutes % 60) + "m" : "")
  return "resets in " + Math.max(1, minutes) + "m"
}

function totalToday(rows) {
  var total = 0
  for (var i = 0; i < (rows || []).length; i++) total += number(rows[i].today) || 0
  return total
}

function anyLimitNear(rows, threshold) {
  var from = number(threshold)
  if (from === null) from = 0.9
  for (var i = 0; i < (rows || []).length; i++) {
    var percent = number(rows[i] && rows[i].limitPercent)
    if (percent !== null && percent >= from) return true
  }
  return false
}

// ------------------------------------------------------------ world clock

// "+0530" -> 330. Returns null when the value is not an offset.
function parseOffsetMinutes(offset) {
  var match = /^([+-])(\d{2}):?(\d{2})$/.exec(String(offset || "").replace(/\s/g, ""))
  if (!match) return null
  var minutes = parseInt(match[2], 10) * 60 + parseInt(match[3], 10)
  return match[1] === "-" ? -minutes : minutes
}

// Difference between a zone and home, e.g. "+5:30h" or "same time".
function offsetLabel(offset, localMinutes) {
  var zone = parseOffsetMinutes(offset)
  var local = number(localMinutes)
  if (zone === null || local === null) return ""
  var diff = zone - local
  if (diff === 0) return "same time"
  var sign = diff > 0 ? "+" : "−"
  var abs = Math.abs(diff)
  var minutes = abs % 60
  return sign + Math.floor(abs / 60) + (minutes ? ":" + (minutes < 10 ? "0" : "") + minutes : "") + "h"
}

function isDayTime(time) {
  var match = /^(\d{1,2}):/.exec(String(time || ""))
  if (!match) return true
  var hour = parseInt(match[1], 10)
  return hour >= 6 && hour < 18
}

module.exports = {
  weatherGlyph: weatherGlyph,
  weatherCondition: weatherCondition,
  useImperial: useImperial,
  localeUsesImperial: localeUsesImperial,
  countryUsesImperial: countryUsesImperial,
  weatherLocationQuery: weatherLocationQuery,
  weatherCountry: weatherCountry,
  weatherReportCountry: weatherReportCountry,
  dayLabel: dayLabel,
  parseWttrReport: parseWttrReport,
  formatTokens: formatTokens,
  formatMoney: formatMoney,
  parseAgents: parseAgents,
  totalToday: totalToday,
  formatResetAt: formatResetAt,
  anyLimitNear: anyLimitNear,
  parseOffsetMinutes: parseOffsetMinutes,
  offsetLabel: offsetLabel,
  isDayTime: isDayTime,
  clamp01: clamp01
}
