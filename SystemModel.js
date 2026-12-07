// /proc readers for the island's system card. Kept pure so they can be tested
// with node and so the QML never has to spawn `sh`/`awk` just to sample a
// counter.

function cpu(text) {
  var line = String(text || "").split("\n")[0] || ""
  var fields = line.trim().split(/\s+/)
  if (fields.length < 5 || fields[0] !== "cpu") return null
  var total = 0
  for (var i = 1; i < fields.length; i++) total += Number(fields[i]) || 0
  return [total, (Number(fields[4]) || 0) + (Number(fields[5]) || 0)]
}

function cpuUsage(previous, current) {
  if (!previous || !current) return 0
  var elapsed = current[0] - previous[0]
  var idle = current[1] - previous[1]
  return elapsed > 0 ? Math.max(0, Math.min(1, 1 - idle / elapsed)) : 0
}

function memory(text) {
  var total = 0
  var available = -1
  var rows = String(text || "").split("\n")
  for (var i = 0; i < rows.length; i++) {
    var match = rows[i].match(/^(MemTotal|MemAvailable|GPUReclaim):\s+(\d+)\s+kB/)
    if (!match) continue
    if (match[1] === "MemTotal") total = Number(match[2])
    else available = (available < 0 ? 0 : available) + Number(match[2])
  }
  if (total <= 0 || available < 0) return 0
  return Math.max(0, Math.min(100, Math.round((total - available) * 100 / total)))
}

function network(text) {
  var rx = 0
  var tx = 0
  var rows = String(text || "").split("\n")
  for (var i = 2; i < rows.length; i++) {
    var match = rows[i].trim().match(/^([^:]+):\s*(.*)$/)
    if (!match || match[1] === "lo") continue
    var fields = match[2].trim().split(/\s+/)
    rx += Number(fields[0]) || 0
    tx += Number(fields[8]) || 0
  }
  return [rx, tx]
}

function rate(bytes) {
  var value = Number(bytes) || 0
  if (value >= 1048576) return (value / 1048576).toFixed(1) + " MB/s"
  if (value >= 1024) return Math.round(value / 1024) + " KB/s"
  return Math.round(value) + " B/s"
}

if (typeof module !== "undefined") {
  module.exports = { cpu: cpu, cpuUsage: cpuUsage, memory: memory, network: network, rate: rate }
}
