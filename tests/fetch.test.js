const test = require("node:test")
const assert = require("node:assert/strict")
const http = require("node:http")
const path = require("node:path")
const { spawn } = require("node:child_process")

const script = path.join(__dirname, "..", "fetch.sh")

function serve(body, chunked) {
  return new Promise(resolve => {
    const server = http.createServer((req, res) => {
      const headers = { "Content-Type": "application/json" }
      if (!chunked) headers["Content-Length"] = Buffer.byteLength(body)
      res.writeHead(200, headers)
      res.end(body)
    })
    server.on("connection", socket => socket.on("error", () => {}))
    server.listen(0, "127.0.0.1", () => {
      resolve({
        url: `http://127.0.0.1:${server.address().port}/`,
        close: () => new Promise(done => server.close(done))
      })
    })
  })
}

function fetchBody(max, url) {
  return new Promise(resolve => {
    const child = spawn(script, [String(max), url])
    let stdout = ""
    child.stdout.setEncoding("utf8")
    child.stdout.on("data", chunk => { stdout += chunk })
    child.on("close", code => resolve({ code, stdout }))
  })
}

test("prints a response that fits the byte budget", async () => {
  const target = await serve('{"lyrics":"ok"}')
  try {
    assert.deepEqual(await fetchBody(64, target.url), {
      code: 0,
      stdout: '{"lyrics":"ok"}'
    })
  } finally {
    await target.close()
  }
})

test("prints a response of exactly the byte budget", async () => {
  const body = "x".repeat(64)
  const target = await serve(body)
  try {
    assert.deepEqual(await fetchBody(64, target.url), { code: 0, stdout: body })
  } finally {
    await target.close()
  }
})

test("discards a declared response larger than the byte budget", async () => {
  const target = await serve("x".repeat(1024))
  try {
    const result = await fetchBody(64, target.url)
    assert.notEqual(result.code, 0)
    assert.equal(result.stdout, "")
  } finally {
    await target.close()
  }
})

test("discards a chunked response larger than the byte budget", async () => {
  const target = await serve("x".repeat(1024), true)
  try {
    const result = await fetchBody(64, target.url)
    assert.notEqual(result.code, 0)
    assert.equal(result.stdout, "")
  } finally {
    await target.close()
  }
})
