const test = require("node:test")
const assert = require("node:assert/strict")
const Settings = require("../Settings.js")

test("fills a bare entry from the cache after disable/re-enable", () => {
  const result = Settings.fill(
    { id: "io.github.kushalmeghani1644.island" },
    { lyrics: true, weather: true, opacity: 0.7 })
  assert.deepEqual(result.settings, { lyrics: true, weather: true, opacity: 0.7 })
  assert.deepEqual(result.cache, { lyrics: true, weather: true, opacity: 0.7 })
  assert.deepEqual(result.missing, { lyrics: true, weather: true, opacity: 0.7 })
})

test("an explicit entry value wins and updates the cache", () => {
  const result = Settings.fill(
    { id: "p", lyrics: false },
    { lyrics: true, weather: true })
  assert.deepEqual(result.settings, { lyrics: false, weather: true })
  assert.deepEqual(result.cache, { lyrics: false, weather: true })
  assert.deepEqual(result.missing, { weather: true })
})

test("a normal entry needs no cache and nothing written back", () => {
  const result = Settings.fill(
    { id: "p", lyrics: true, opacity: 0.5 },
    {})
  assert.deepEqual(result.settings, { lyrics: true, opacity: 0.5 })
  assert.deepEqual(result.cache, { lyrics: true, opacity: 0.5 })
  assert.equal(result.missing, null)
})

test("a complete entry with a matching cache writes nothing back", () => {
  const result = Settings.fill(
    { id: "p", lyrics: true },
    { lyrics: true })
  assert.deepEqual(result.settings, { lyrics: true })
  assert.equal(result.missing, null)
})

test("no entry (disabled) keeps the cache for the next enable", () => {
  const result = Settings.fill(null, { lyrics: true })
  assert.deepEqual(result.settings, {})
  assert.deepEqual(result.cache, { lyrics: true })
  assert.equal(result.missing, null)
})

test("ids are never settings and inputs are not mutated", () => {
  const entry = { id: "p", lyrics: true }
  const saved = { id: "ignored", weather: true }
  const result = Settings.fill(entry, saved)
  assert.deepEqual(entry, { id: "p", lyrics: true })
  assert.deepEqual(saved, { id: "ignored", weather: true })
  assert.deepEqual(result.settings, { lyrics: true, weather: true })
  assert.equal(result.cache.id, undefined)
})

test("nested values survive the round trip", () => {
  const clocks = [{ label: "NYC", tz: "America/New_York" }]
  const first = Settings.fill({ id: "p", clocks }, {})
  const second = Settings.fill({ id: "p" }, first.cache)
  assert.deepEqual(second.settings, { clocks })
  assert.deepEqual(second.missing, { clocks })
})

test("non-records never become settings", () => {
  for (const value of [undefined, null, "x", 3, [], true]) {
    const result = Settings.fill(value, value)
    assert.deepEqual(result.settings, {})
    assert.deepEqual(result.cache, {})
    assert.equal(result.missing, null)
  }
})

test("lyrics are on unless the entry explicitly disables them", () => {
  assert.equal(Settings.lyricsEnabled({}), true)
  assert.equal(Settings.lyricsEnabled({ id: "p" }), true)
  assert.equal(Settings.lyricsEnabled({ lyrics: true }), true)
  assert.equal(Settings.lyricsEnabled({ lyrics: false }), false)
  for (const value of [undefined, null, "x", 3, [], true]) {
    assert.equal(Settings.lyricsEnabled(value), true)
  }
})
