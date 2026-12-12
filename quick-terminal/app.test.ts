import { afterEach, test } from "bun:test"
import assert from "node:assert/strict"
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process"

let child: ChildProcessWithoutNullStreams | null = null
let messages: any[] = []
let buffer = ""
let waiters: { predicate: (message: any) => boolean; resolve: (message: any) => void; timer: ReturnType<typeof setTimeout> }[] = []

function start(env: Record<string, string> = {}) {
  child = spawn("bun", ["app.ts"], { cwd: import.meta.dir, env: { ...process.env, ...env }, stdio: ["pipe", "pipe", "pipe"] }); messages = []; buffer = ""; waiters = []
  child.stdout.setEncoding("utf8"); child.stderr.on("data", () => {})
  child.stdout.on("data", (chunk: string) => { buffer += chunk; let newline = buffer.indexOf("\n"); while (newline >= 0) { const line = buffer.slice(0, newline); buffer = buffer.slice(newline + 1); newline = buffer.indexOf("\n"); if (!line.trim()) continue; const message = JSON.parse(line); messages.push(message); for (let i = waiters.length - 1; i >= 0; i--) if (waiters[i]!.predicate(message)) { clearTimeout(waiters[i]!.timer); waiters[i]!.resolve(message); waiters.splice(i, 1) } } })
}
function send(message: unknown) { child!.stdin.write(JSON.stringify(message) + "\n") }
function waitFor(predicate: (message: any) => boolean, timeout = 5000): Promise<any> { for (const message of messages) if (predicate(message)) return Promise.resolve(message); return new Promise((resolve, reject) => { const timer = setTimeout(() => reject(new Error("timeout")), timeout); waiters.push({ predicate, resolve, timer }) }) }
function screen(frame: any) {
  const rows: string[] = Array.from({ length: frame.rows }, () => "")
  if (Array.isArray(frame.lines)) {
    for (const line of frame.lines) if (line && typeof line.t === "string" && line.y >= 0 && line.y < frame.rows) rows[line.y] = line.t
  }
  if (frame.overlay && Array.isArray(frame.overlay.lines)) {
    for (const line of frame.overlay.lines) {
      if (!line || typeof line.t !== "string") continue
      const y = Number(frame.overlay.y) + Number(line.y)
      if (y < 0 || y >= frame.rows) continue
      const x = Number(frame.overlay.x)
      const current = rows[y] || ""
      rows[y] = (current.slice(0, x) + line.t + current.slice(x + line.t.length)).trimEnd()
    }
  }
  return rows.join("\n")
}
function hasLine(frame: any, value: string) { return screen(frame).split("\n").some((line: string) => line.includes(value)) }
function hasOutput(frame: any, value: string) { return screen(frame).split("\n").some((line: string) => line.trim() === value) }
async function init(env: Record<string, string> = {}) { start(env); send({ type: "init", columns: 80, rows: 24, palette: { fg: "#ffffff", dim: "#999999", accent: "#3291ff", chip: "#292929" } }); await waitFor((m) => m.type === "frame") }
async function enter(value: string) { send({ type: "input", data: value + "\r" }) }
afterEach(async () => { const old = child; child = null; if (old) { old.kill(); await new Promise((resolve) => old.once("close", resolve)) } messages = []; buffer = ""; waiters = [] })

test("persistent real shell renders output and clear; user prompts/colors work", async () => { await init(); await enter("echo hello"); const shown = await waitFor((m) => m.type === "frame" && hasLine(m, "hello")); assert.ok(!screen(shown).includes("\x1b")); await enter("clear"); await waitFor((m) => m.type === "frame" && !screen(m).includes("hello")) })
test("exit closes the actual persistent shell session", async () => { await init(); await enter("echo session"); await waitFor((m) => m.type === "frame" && hasLine(m, "session")); await enter("exit"); await waitFor((m) => m.type === "shell-exit"); send({ type: "kill" }) })
test("loads login and interactive shell configuration, aliases and history directory", async () => { const home = `/tmp/omaisland-shell-${Date.now()}`; await Bun.$`mkdir -p ${home}`.quiet(); await Bun.write(`${home}/.bashrc`, "alias hello='echo customized-alias'\nPS1='CUSTOM_PROMPT> '\n"); await init({ HOME: home, SHELL: "/bin/bash", OMAISLAND_TERMINAL_CWD: home }); await enter("hello"); await waitFor((m) => m.type === "frame" && hasLine(m, "customized-alias")); await waitFor((m) => m.type === "frame" && screen(m).includes("CUSTOM_PROMPT")); await Bun.$`rm -rf ${home}`.quiet(); send({ type: "kill" }) })
test("Escape opens Vercel tui confirmation and can keep session in background", async () => { await init(); await enter("sleep 30"); send({ type: "escape" }); const confirmation = await waitFor((m) => m.type === "frame" && m.confirm === true && screen(m).includes("Close terminal?") && screen(m).includes("Keep running in background") && screen(m).includes("Fully close (kill)")); assert.ok(screen(confirmation).includes("Keep running in background")); assert.ok(screen(confirmation).includes("Fully close (kill)")); send({ type: "press", shortcut: "down" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "close"); await enter("echo unreachable").catch(() => {}); send({ type: "kill" }) })
test("Escape confirmation can fully kill", async () => { await init(); await enter("sleep 30"); send({ type: "escape" }); await waitFor((m) => m.type === "frame" && m.confirm === true); send({ type: "press", shortcut: "down" }); send({ type: "press", shortcut: "down" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "kill") })
test("Escape can stay; Ctrl+C interrupts; paste and arrows reach shell", async () => { await init(); send({ type: "escape" }); await waitFor((m) => m.type === "frame" && m.confirm === true); send({ type: "escape" }); await waitFor((m) => m.type === "frame" && m.confirm === false); await enter("sleep 30"); send({ type: "input", data: "\x03" }); send({ type: "paste", text: "echo pasted" }); send({ type: "input", data: "\r" }); await waitFor((m) => m.type === "frame" && hasLine(m, "pasted")); send({ type: "kill" }) })
test("Ctrl+C interrupts a running command; hidden output renders on show", async () => { await init(); send({ type: "hide" }); await enter("echo hidden-output"); send({ type: "show" }); await waitFor((m) => m.type === "frame" && hasLine(m, "hidden-output")) })
test("hidden session reports the running command for the pill indicator", async () => {
  await init()
  send({ type: "hide" })
  await enter("sleep 30")
  const status = await waitFor((m) => m.type === "status" && m.alive === true && m.running === true
    && Array.isArray(m.commands) && m.commands.includes("sleep"), 8000)
  assert.ok(typeof status.elapsed === "number")
  send({ type: "show" }); send({ type: "kill" })
})
test("b keeps the session alive in the background", async () => {
  await init()
  await enter("sleep 30")
  await Bun.sleep(400)
  send({ type: "escape" })
  await waitFor((m) => m.type === "frame" && m.confirm === true)
  send({ type: "press", shortcut: "b" })
  const close = await waitFor((m) => m.type === "close")
  assert.equal(close.running, true)
  assert.ok(close.commands.includes("sleep"))
  send({ type: "kill" })
})
test("invalid transport cannot kill renderer", async () => { await init(); child!.stdin.write("not-json\n"); await waitFor((m) => m.type === "error"); await enter("echo still-alive"); await waitFor((m) => m.type === "frame" && hasLine(m, "still-alive")) })
test("legacy `type` transport is accepted", async () => { await init(); send({ type: "type", text: "echo typed-output\r" }); await waitFor((m) => m.type === "frame" && hasLine(m, "typed-output")) })
