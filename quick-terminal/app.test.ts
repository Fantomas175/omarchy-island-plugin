import { afterEach, test } from "bun:test"
import assert from "node:assert/strict"
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process"

let child: ChildProcessWithoutNullStreams | null = null
let messages: any[] = []
let buffer = ""
let waiters: { predicate: (message: any) => boolean; resolve: (message: any) => void; timer: ReturnType<typeof setTimeout> }[] = []

function start() {
  child = spawn("bun", ["app.ts"], { cwd: import.meta.dir, stdio: ["pipe", "pipe", "pipe"] }); messages = []; buffer = ""; waiters = []
  child.stdout.setEncoding("utf8"); child.stderr.on("data", () => {})
  child.stdout.on("data", (chunk: string) => { buffer += chunk; let newline = buffer.indexOf("\n"); while (newline >= 0) { const line = buffer.slice(0, newline); buffer = buffer.slice(newline + 1); newline = buffer.indexOf("\n"); if (!line.trim()) continue; const message = JSON.parse(line); messages.push(message); for (let i = waiters.length - 1; i >= 0; i--) if (waiters[i]!.predicate(message)) { clearTimeout(waiters[i]!.timer); waiters[i]!.resolve(message); waiters.splice(i, 1) } } })
}
function send(message: unknown) { child!.stdin.write(JSON.stringify(message) + "\n") }
function waitFor(predicate: (message: any) => boolean, timeout = 5000): Promise<any> { for (const message of messages) if (predicate(message)) return Promise.resolve(message); return new Promise((resolve, reject) => { const timer = setTimeout(() => reject(new Error("timeout")), timeout); waiters.push({ predicate, resolve, timer }) }) }
function screen(frame: any) { let result = ""; const columns = frame.columns; for (let y = 0; y < frame.rows; y++) { let line = ""; for (let x = 0; x < columns; x++) line += frame.cells[y * columns + x]?.text || ""; result += line.trimEnd() + "\n" } return result }
async function init() { start(); send({ type: "init", columns: 80, rows: 24, palette: { fg: "#ffffff", dim: "#999999", accent: "#3291ff", chip: "#292929" } }); await waitFor((m) => m.type === "frame") }
afterEach(async () => { const old = child; child = null; if (old) { old.kill(); await new Promise((resolve) => old.once("close", resolve)) } messages = []; buffer = ""; waiters = [] })

test("renders cells, streams output, preserves output while hidden, and copies", async () => { await init(); send({ type: "type", text: "printf 'hello\\nworld\\n'" }); send({ type: "press", shortcut: "enter" }); const frame = await waitFor((m) => m.type === "frame" && screen(m).includes("[exit 0]")); const rendered = screen(frame); assert.ok(rendered.includes("hello")); assert.ok(rendered.includes("world")); assert.ok(frame.cells.every((cell: any) => cell.fg !== undefined && cell.bg !== undefined && cell.bold !== undefined && cell.inverse !== undefined)); send({ type: "hide" }); send({ type: "press", shortcut: "ctrl+shift+c" }); const copied = await waitFor((m) => m.type === "copy"); assert.ok(String(copied.text).includes("hello")); assert.ok(String(copied.text).includes("[exit 0]")) })
test("cancel interrupts foreground work but leaves renderer available", async () => { await init(); send({ type: "type", text: "sleep 30" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "frame" && m.running === true); send({ type: "cancel" }); await waitFor((m) => m.type === "frame" && screen(m).includes("[cancelled]")) })
test("kill terminates a running process", async () => { await init(); send({ type: "type", text: "sleep 30" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "frame" && m.running === true); send({ type: "kill" }); await waitFor((m) => m.type === "frame" && screen(m).includes("[cancelled]")) })
test("Ctrl+B starts background work", async () => { await init(); send({ type: "type", text: "sleep 30" }); send({ type: "press", shortcut: "ctrl+b" }); await waitFor((m) => m.type === "frame" && m.background === 1); send({ type: "kill" }) })
test("invalid transport cannot kill renderer", async () => { await init(); child!.stdin.write("not-json\n"); await waitFor((m) => m.type === "error"); send({ type: "type", text: "echo still-alive" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "frame" && screen(m).includes("still-alive")) })
test("ANSI/control noise is stripped", async () => { await init(); send({ type: "type", text: "printf '\\033[31mred\\033[0m\\n'" }); send({ type: "press", shortcut: "enter" }); const frame = await waitFor((m) => m.type === "frame" && screen(m).includes("[exit 0]")); assert.ok(screen(frame).includes("red")); assert.ok(!screen(frame).includes("\x1b")) })
test("output is bounded", async () => { await init(); send({ type: "type", text: "for i in {1..30000}; do echo line-$i; done" }); send({ type: "press", shortcut: "enter" }); await waitFor((m) => m.type === "frame" && screen(m).includes("[exit 0]"), 30_000); send({ type: "press", shortcut: "ctrl+shift+c" }); const copied = await waitFor((m) => m.type === "copy"); const output = String(copied.text); assert.ok(output.length <= 256_000); assert.ok(output.includes("[older output truncated]")) }, 30_000)
