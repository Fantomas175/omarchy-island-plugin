const test = require("node:test")
const assert = require("node:assert/strict")
const BatteryModel = require("../BatteryModel.js")

test("parses battery status key/value output", () => {
  assert.deepEqual(BatteryModel.parseStatus(
    "percentage\t64%\nstate\tdischarging\nrate\t10.9W\nsize\t32Wh\n"
  ), {
    percentage: "64%",
    state: "discharging",
    rate: "10.9W",
    size: "32Wh"
  })
})

test("summarizes a rolling 24-hour usage window and rejects invalid levels", () => {
  const now = 1_700_000_123
  const current = now - now % 3600
  const hours = {
    [current]: { level: 64, screen: 1200, used: 2.5 },
    [current - 3600]: { level: 67, screen: 4000, used: 1.5 },
    [current - 7200]: { level: -1, screen: -1, used: -2 },
    [current - 3 * 3600]: null,
    [current - 23 * 3600]: { level: 101 }
  }
  const summary = BatteryModel.usageSummary(hours, now)

  assert.equal(summary.columns.length, 24)
  assert.deepEqual(summary.columns[0], {
    start: current - 23 * 3600,
    level: -1,
    screen: 0,
    used: 0
  })
  assert.equal(summary.columns[21].level, -1)
  assert.equal(summary.columns[20].level, -1)
  assert.equal(summary.columns[22].screen, 3600)
  assert.equal(summary.columns[23].level, 64)
  assert.equal(summary.screen, 4800)
  assert.equal(summary.used, 4)
})

test("parses available power profiles without accepting drivers or malformed names", () => {
  assert.deepEqual(BatteryModel.parseProfiles(
    "* balanced:\n    PlatformDriver:\tplaceholder\n"
    + "  power-saver:\n    PlatformDriver:\tplaceholder\n"
    + "  performance:\n  bad profile:\n"
  ), ["balanced", "power-saver", "performance"])
})

test("accepts only plain icon names from notification metadata", () => {
  assert.equal(BatteryModel.safeIconName("org.example.App"), "org.example.App")
  assert.equal(BatteryModel.safeIconName("/tmp/notification.png"), "")
  assert.equal(BatteryModel.safeIconName("image://qsimage/1/2"), "")
})

test("bounds notification strings while preserving markup-shaped text literally", () => {
  const markup = '<img src="https://example.invalid/pixel">'
  assert.equal(BatteryModel.notificationText(markup, 512), markup)
  assert.equal(BatteryModel.notificationText("hello\u0000world", 512), "helloworld")
  assert.equal(BatteryModel.notificationText("abcdef", 3), "abc")
})

test("keeps actionable notification buttons while excluding default and settings entries", () => {
  assert.deepEqual(BatteryModel.notificationActions([
    "default", "Open", "reply", "Reply", "settings", "Settings", "archive", "Archive"
  ]), [
    { label: "Reply", index: 1 },
    { label: "Archive", index: 2 }
  ])
})

test("localizes numeric portions without changing battery units", () => {
  assert.equal(BatteryModel.localizeReading("10.9W", (value, decimals) =>
    Number(value).toFixed(decimals).replace(".", ",")), "10,9W")
  assert.equal(BatteryModel.localizeReading("1h 54m", value => String(value)), "1h 54m")
})
