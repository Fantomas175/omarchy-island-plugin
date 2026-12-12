// Pure cell rendering helpers for the in-pill terminal. Kept QML-free for tests.
var BASIC_COLORS = [
  "#000000", "#cd3131", "#0dbc79", "#e5e510", "#2472c8", "#bc3fbc", "#11a8cd", "#e5e5e5",
  "#666666", "#f14c4c", "#23d18b", "#f5f543", "#3b8eea", "#d670d6", "#29b8db", "#ffffff"
]
function clamp(value, low, high) { var n = Number(value); if (!isFinite(n)) return low; return Math.max(low, Math.min(high, n)) }
function paletteColor(index) {
  var n = Math.max(0, Math.min(255, Math.floor(Number(index) || 0)))
  if (n < 16) return BASIC_COLORS[n]
  if (n < 232) {
    var value = n - 16, r = Math.floor(value / 36), g = Math.floor((value % 36) / 6), b = value % 6
    function component(level) { return level === 0 ? 0 : 55 + level * 40 }
    return "#" + [component(r), component(g), component(b)].map(function(part) { var hex = part.toString(16); return hex.length < 2 ? "0" + hex : hex }).join("")
  }
  var hexGray = Math.round(clamp(8 + (n - 232) * 10, 0, 255)).toString(16); if (hexGray.length < 2) hexGray = "0" + hexGray
  return "#" + hexGray + hexGray + hexGray
}
function resolveColor(value, fallback) { if (value === undefined || value === null || value === "" || value === "default") return fallback; if (typeof value === "number") return paletteColor(value); return String(value) }
function colorToHex(value) { var raw = String(value || "").trim(); if (!raw) return "#ffffff"; if (raw[0] !== "#") return raw; if (raw.length === 9) return "#" + raw.slice(3); return raw }
function cellForeground(cell, fallbackFg, fallbackBg) { cell = cell || {}; var fg = resolveColor(cell.fg, fallbackFg), bg = resolveColor(cell.bg, fallbackBg || "#000000"); return cell.inverse ? bg : fg }
function cellBackground(cell, fallbackFg, fallbackBg) { cell = cell || {}; var fg = resolveColor(cell.fg, fallbackFg || "#ffffff"), bg = resolveColor(cell.bg, fallbackBg || "#000000"); return cell.inverse ? fg : bg }
if (typeof module !== "undefined") module.exports = { paletteColor, resolveColor, colorToHex, cellForeground, cellBackground }
