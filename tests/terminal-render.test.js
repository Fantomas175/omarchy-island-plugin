const test = require("node:test")
const assert = require("node:assert/strict")
const TerminalRender = require("../TerminalRender.js")

test("maps terminal palette indexes, true color and defaults", () => {
  assert.equal(TerminalRender.paletteColor(0), "#000000")
  assert.equal(TerminalRender.paletteColor(15), "#ffffff")
  assert.equal(TerminalRender.paletteColor(196), "#ff0000")
  assert.equal(TerminalRender.paletteColor(231), "#ffffff")
  assert.equal(TerminalRender.paletteColor(255), "#eeeeee")
  assert.equal(TerminalRender.resolveColor("default", "#abcdef"), "#abcdef")
  assert.equal(TerminalRender.resolveColor(6, "#abcdef"), TerminalRender.paletteColor(6))
  assert.equal(TerminalRender.resolveColor("#123456", "#abcdef"), "#123456")
})

test("resolves inverse cells against cell foreground and background", () => {
  const cell = { fg: "#111111", bg: "#eeeeee", inverse: true }
  assert.equal(TerminalRender.cellForeground(cell, "#ffffff", "#000000"), "#eeeeee")
  assert.equal(TerminalRender.cellBackground(cell, "#ffffff", "#000000"), "#111111")
  assert.equal(TerminalRender.cellForeground({ fg: "default", bg: "default" }, "#ffffff", "#000000"), "#ffffff")
  assert.equal(TerminalRender.cellBackground({ fg: "default", bg: "default" }, "#ffffff", "#000000"), "#000000")
})

test("converts Qt alpha color output without emitting Qt-only syntax", () => {
  assert.equal(TerminalRender.colorToHex("#ffffffff"), "#ffffff")
  assert.equal(TerminalRender.colorToHex("#80ff0000"), "#ff0000")
  assert.equal(TerminalRender.colorToHex("#ff0000"), "#ff0000")
})
