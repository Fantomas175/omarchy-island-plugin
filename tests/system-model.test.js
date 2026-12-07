const test = require("node:test")
const assert = require("node:assert/strict")
const System = require("../SystemModel.js")

test("reads aggregate CPU counters and computes usage", () => {
  assert.deepEqual(System.cpu("cpu  100 0 50 800 50 0 0 0 0 0\ncpu0 1 2 3 4 5 6 7 8 9 9\n"), [1000, 850])
  assert.equal(System.cpu("intr 1\n"), null)
  assert.ok(Math.abs(System.cpuUsage([1000, 850], [2000, 1700]) - 0.15) < 1e-9)
  assert.equal(System.cpuUsage(null, [2000, 1700]), 0)
})

test("reports used memory from MemTotal and MemAvailable", () => {
  assert.equal(System.memory("MemTotal:        1000 kB\nMemAvailable:     250 kB\nSwapTotal: 1 kB\n"), 75)
  assert.equal(System.memory("MemTotal: 1000 kB\nMemAvailable: 1000 kB\n"), 0)
  assert.equal(System.memory(""), 0)
})

test("sums every non-loopback interface for network totals", () => {
  const table = "Inter-|   Receive                                                |  Transmit\n"
    + " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
    + "    lo: 999 0 0 0 0 0 0 0 999 0 0 0 0 0 0 0\n"
    + " wlan0: 100 0 0 0 0 0 0 0 40 0 0 0 0 0 0 0\n"
    + " eth0: 200 0 0 0 0 0 0 0 60 0 0 0 0 0 0 0\n"
  assert.deepEqual(System.network(table), [300, 100])
})

test("formats transfer rates the way the card shows them", () => {
  assert.equal(System.rate(512), "512 B/s")
  assert.equal(System.rate(2048), "2 KB/s")
  assert.equal(System.rate(5 * 1048576), "5.0 MB/s")
})
