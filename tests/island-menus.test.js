const test = require("node:test")
const assert = require("node:assert/strict")
const Menus = require("../IslandMenus.js")

const wttr = JSON.stringify({
  current_condition: [{
    temp_C: "26", temp_F: "79",
    FeelsLikeC: "27", FeelsLikeF: "81",
    humidity: "44", windspeedKmph: "16", precipMM: "0.4", precipInches: "0.02",
    weatherCode: "116", weatherDesc: [{ value: "Partly cloudy" }]
  }],
  nearest_area: [{ areaName: [{ value: "Indore" }], country: [{ value: "India" }] }],
  weather: [
    { date: "2026-12-10", maxtempC: "30", mintempC: "19", maxtempF: "86", mintempF: "66", hourly: [{ weatherCode: "113" }] },
    { date: "2026-12-11", maxtempC: "29", mintempC: "17", maxtempF: "85", mintempF: "63", hourly: [{ weatherCode: "296" }] },
    { date: "2026-12-12", maxtempC: "28", mintempC: "16", maxtempF: "83", mintempF: "61", hourly: [{ weatherCode: "338" }] },
    { date: "2026-12-13", maxtempC: "27", mintempC: "15", maxtempF: "81", mintempF: "59", hourly: [{ weatherCode: "113" }] }
  ]
})

test("parses wttr's current conditions, today and the next two days", () => {
  const report = Menus.parseWttrReport(wttr, false, 42)
  assert.equal(report.location, "Indore")
  assert.equal(report.condition, "Partly cloudy")
  assert.equal(report.temp, "+26°C")
  assert.equal(report.feels, "+27°C")
  assert.equal(report.humidity, "44%")
  assert.equal(report.wind, "16 km/h")
  assert.equal(report.precip, "0.4 mm")
  assert.equal(report.days.length, 3)
  assert.deepEqual(report.days.map(d => d.label), ["Thu", "Fri", "Sat"])
  assert.equal(report.days[0].high, "30°")
  assert.equal(report.days[0].low, "19°")
  assert.equal(report.updatedAt, 42)
  assert.notEqual(report.glyph, "")
})

test("prefixes only positive readings with a plus", () => {
  const at = (temp_C, temp_F) => Menus.parseWttrReport(JSON.stringify({
    current_condition: [{ temp_C: String(temp_C), temp_F: String(temp_F), weatherCode: "113" }]
  }), false).temp
  // Metric reports read the C value; check the unit-picking side separately.
  assert.equal(at(0, 32), "0°C")
  assert.equal(at(-3, 27), "-3°C")
  assert.equal(Menus.parseWttrReport(JSON.stringify({
    current_condition: [{ temp_C: "0", temp_F: "0", weatherCode: "113" }]
  }), true).temp, "0°F")
})

test("picks Fahrenheit and mph for an imperial report", () => {
  const report = Menus.parseWttrReport(wttr, true)
  assert.equal(report.temp, "+79°F")
  assert.equal(report.wind, "10 mph")
  assert.equal(report.precip, "0.02 in")
  assert.equal(report.days[0].high, "86°")
})

test("finds a configured place: coordinates first, then name, else blank", () => {
  assert.equal(
    Menus.weatherLocationQuery(JSON.stringify({ name: "Paris", latitude: 48.85, longitude: 2.35 })),
    "48.85,2.35")
  assert.equal(
    Menus.weatherLocationQuery(JSON.stringify({ name: "New York", latitude: null, longitude: null })),
    "New%20York")
  assert.equal(
    Menus.weatherLocationQuery(JSON.stringify({ name: "  Bengaluru ", latitude: 500, longitude: 2 })),
    "Bengaluru")
  assert.equal(Menus.weatherLocationQuery(JSON.stringify({ latitude: 1, longitude: 2 })), "1,2")
  for (const value of ["", "junk", "{}", "[]", "null", JSON.stringify({ name: "" })]) {
    assert.equal(Menus.weatherLocationQuery(value), "")
  }
  assert.equal(Menus.weatherCountry(JSON.stringify({ country: "US" })), "US")
  assert.equal(Menus.weatherCountry("junk"), "")
  assert.equal(Menus.weatherReportCountry(JSON.stringify({
    nearest_area: [{ country: [{ value: "India" }] }]
  })), "India")
  assert.equal(Menus.weatherReportCountry("junk"), "")
})

test("rejects junk weather responses instead of throwing", () => {
  for (const value of ["", "not json", "{}", "[]", "null"]) {
    assert.equal(Menus.parseWttrReport(value, false), null)
  }
})

test("units follow the country first, then the locale", () => {
  assert.equal(Menus.useImperial("en_US.UTF-8", ""), true)
  assert.equal(Menus.useImperial("en_IN.UTF-8", "India"), false)
  assert.equal(Menus.useImperial("en_GB.UTF-8", "United States"), true)
  assert.equal(Menus.useImperial("en_GB.UTF-8", "India"), false)
  assert.equal(Menus.useImperial("en_US.UTF-8", "India", "metric"), false)
  assert.equal(Menus.useImperial("en_GB.UTF-8", "India", "imperial"), true)
  assert.equal(Menus.useImperial("en_US.UTF-8", "United States", "metric"), false)
  assert.equal(Menus.useImperial("", ""), false)
})

test("formats token counts compactly", () => {
  assert.equal(Menus.formatTokens(0), "0")
  assert.equal(Menus.formatTokens(999), "999")
  assert.equal(Menus.formatTokens(1500), "1.5K")
  assert.equal(Menus.formatTokens(69000000), "69M")
  assert.equal(Menus.formatTokens(1200000000), "1.2B")
  assert.equal(Menus.formatTokens(undefined), "0")
})

test("parses agent usage, normalizes limits and drops empty records", () => {
  const raw = JSON.stringify([
    {
      id: "codex", name: "Codex", ready: true, todayTotalTokens: 1500000,
      limits: [{ label: "Weekly", percent: 0.45, resetsAt: "2026-12-12T00:00:00Z" }]
    },
    {
      id: "deepseek", name: "DeepSeek", ready: true, tierLabel: "Prepaid",
      balance: { remaining: 3.5, currency: "USD" }
    },
    { id: "empty", name: "Empty", ready: false },
    { id: "quiet", name: "Quiet", ready: true, todayTotalTokens: 0 }
  ])
  const rows = Menus.parseAgents(raw)
  assert.deepEqual(rows.map(r => r.id), ["codex", "deepseek"])
  assert.equal(rows[0].todayText, "1.5M")
  assert.equal(rows[0].limitLabel, "Weekly")
  assert.ok(Math.abs(rows[0].limitPercent - 0.45) < 0.0001)
  assert.equal(rows[0].limits.length, 1)
  assert.equal(rows[1].balanceText, "$3.50")
  assert.equal(Menus.totalToday(rows), 1500000)
})

test("prefers an Omarchy limit title while retaining label-only records", () => {
  const rows = Menus.parseAgents(JSON.stringify([
    { id: "x", name: "X", limits: [{ title: "Weekly", label: "Weekly (7-day)", percent: 0.5 }] }
  ]))
  assert.equal(rows[0].limitLabel, "Weekly")
  assert.equal(rows[0].limits[0].label, "Weekly")
})

test("limits sort ahead of raw usage and 0..1 records keep their value", () => {
  const rows = Menus.parseAgents(JSON.stringify([
    { id: "a", name: "A", todayTotalTokens: 900, limits: [] },
    { id: "b", name: "B", limits: [{ label: "Session", percent: 0.12 }] }
  ]))
  assert.deepEqual(rows.map(r => r.id), ["b", "a"])
  assert.ok(Math.abs(rows[0].limitPercent - 0.12) < 0.0001)
})

test("flags an agent whose worst limit is near", () => {
  const rows = Menus.parseAgents(JSON.stringify([
    { id: "a", name: "A", limits: [{ label: "Weekly", percent: 0.95 }] }
  ]))
  assert.equal(Menus.anyLimitNear(rows), true)
  assert.equal(Menus.anyLimitNear(rows, 0.99), false)
  assert.equal(Menus.anyLimitNear(rows, 0), true)
  assert.equal(Menus.anyLimitNear([{ limitPercent: 0 }], 0), true)
  assert.equal(Menus.anyLimitNear([]), false)
})

test("counts down a reset time and stays quiet without one", () => {
  const start = Date.UTC(2026, 11, 10, 12, 0, 0)
  assert.equal(Menus.formatResetAt("2026-12-10T12:45:00Z", start), "resets in 45m")
  assert.equal(Menus.formatResetAt("2026-12-10T14:30:00Z", start), "resets in 2h 30m")
  assert.equal(Menus.formatResetAt("2026-12-12T15:00:00Z", start), "resets in 2d 3h")
  assert.equal(Menus.formatResetAt("2026-12-10T11:00:00Z", start), "resets now")
  assert.equal(Menus.formatResetAt("", start), "")
  assert.equal(Menus.formatResetAt("garbage", start), "")
})

test("formats world-clock offsets from home", () => {
  assert.equal(Menus.parseOffsetMinutes("+0530"), 330)
  assert.equal(Menus.parseOffsetMinutes("-0330"), -210)
  assert.equal(Menus.parseOffsetMinutes("nope"), null)
  assert.equal(Menus.offsetLabel("+0530", 0), "+5:30h")
  assert.equal(Menus.offsetLabel("-0330", 0), "−3:30h")
  assert.equal(Menus.offsetLabel("+0000", 0), "same time")
  assert.equal(Menus.offsetLabel("+0100", 60), "same time")
  assert.equal(Menus.offsetLabel("bad", 0), "")
})

test("knows day from night for the clock rows", () => {
  assert.equal(Menus.isDayTime("06:00"), true)
  assert.equal(Menus.isDayTime("17:59"), true)
  assert.equal(Menus.isDayTime("18:00"), false)
  assert.equal(Menus.isDayTime("05:59"), false)
  assert.equal(Menus.isDayTime(""), true)
})
