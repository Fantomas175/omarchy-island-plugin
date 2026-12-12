import { spawn, type ChildProcess } from "node:child_process"
import {
  createKeymap,
  createTestApp,
  defaultTheme,
  drawHelp,
  Input,
  matchesShortcut,
  ScrollArea,
  text,
  wrap,
  type Frame,
  type Key,
  type StyleInput,
  type Theme,
} from "tui"

const MAX_OUTPUT_CHARS = 256_000
const MAX_COMMAND_HISTORY = 100
const CWD = process.env.OMAISLAND_TERMINAL_CWD || process.cwd()
const ANSI_OSC = /\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)/g
const ANSI_CSI = /(?:\x1B\[|\x9B)[0-?]*[ -/]*[@-~]/g
const ANSI_OTHER = /\x1B[@-_]/g
type HexColor = `#${string}`
type JsonMessage = { type?: string; [key: string]: unknown }

function stripAnsi(value: string) {
  return value.replace(ANSI_OSC, "").replace(ANSI_CSI, "").replace(ANSI_OTHER, "").replace(/\u0000/g, "")
}
function normalizeOutput(value: string) { return stripAnsi(value).replace(/\r\n/g, "\n").replace(/\r/g, "\n") }
function send(message: unknown): boolean { return process.stdout.write(JSON.stringify(message) + "\n") }
function emitError(message: string) { send({ type: "error", message }) }

let output = [
  "OmaIsland quick terminal",
  "Run instant commands. Output stays while hidden.",
  "Enter run · Ctrl+B background · Ctrl+C cancel · Ctrl+Shift+C copy · Ctrl+L clear",
  "",
].join("\n")
let command = ""
let history: string[] = []
let historyIndex = -1
let historyDraft = ""
let foreground: ChildProcess | null = null
let background = new Map<number, ChildProcess>()
let nextBackgroundId = 1
let cancelled = new Set<ChildProcess>()
let lastExitCode: number | null = null
let lastSignal: string | null = null
let app: ReturnType<typeof createTestApp> | null = null
let copyCursor = 0

const keymap = createKeymap([
  { keys: "enter", action: "run", description: "run" },
  { keys: "ctrl+b", action: "background", description: "background" },
  { keys: "ctrl+c", action: "cancel", description: "cancel" },
  { keys: "ctrl+shift+c", action: "copy", description: "copy" },
  { keys: "ctrl+v", action: "paste", description: "paste" },
  { keys: "ctrl+l", action: "clear", description: "clear" },
  { keys: "up", action: "history", description: "history" },
  { keys: "escape", action: "hide", description: "hide" },
])

function appendBounded(value: string) {
  let next = output + value
  if (next.length > MAX_OUTPUT_CHARS) next = "[older output truncated]\n" + next.slice(next.length - MAX_OUTPUT_CHARS + 32)
  output = next
  render()
}
function appendLine(value: string) { appendBounded((output.length === 0 || output.endsWith("\n") ? "" : "\n") + value + "\n") }
function appendText(value: string) { appendBounded(value) }
function outputLines(width: number) {
  const result: string[] = []
  const columns = Math.max(1, width)
  for (const line of output.split("\n")) {
    if (line === "") { result.push(""); continue }
    result.push(...wrap(line, columns))
  }
  return result.length > 0 ? result : [""]
}

function hexColor(value: string | undefined, fallback: HexColor): HexColor {
  return (value && value.startsWith("#") ? value : fallback) as HexColor
}
function pillTheme(palette: Record<string, string> = {}): Theme {
  const fg = hexColor(palette.fg, "#ffffff")
  const dim = hexColor(palette.dim, "#a1a1a1")
  const accent = hexColor(palette.accent, "#3291ff")
  const chip = hexColor(palette.chip, "#292929")
  const fieldStyle: StyleInput = { fg, bg: chip }
  return {
    ...defaultTheme,
    primary: { fg: accent, bold: true },
    success: { fg: hexColor(palette.success, "#30d158") },
    destructive: { fg: hexColor(palette.urgent, "#ff453a") },
    warning: { fg: hexColor(palette.orange, "#ff9f0a") },
    info: { fg: accent },
    muted: { fg: dim },
    highlight: { fg, bg: chip },
    selected: { fg: accent, bold: true },
    code: { fg: accent },
    link: { fg: accent, underline: true },
    heading: { fg, bold: true },
    border: { fg: dim },
    match: { fg: accent, bold: true },
    disabled: { fg: dim },
    hover: { fg, bg: chip },
    active: { fg: accent, bg: chip },
    selection: { fg, bg: chip },
    focusBorder: { fg: accent },
    surface: fieldStyle,
  }
}

let renderTimer: ReturnType<typeof setTimeout> | null = null
let renderBackpressure = false
let renderPending = false
let renderHidden = false
let lastFrameKey = ""

function drainCopied() {
  if (!app) return
  const copied = app.copied()
  for (; copyCursor < copied.length; copyCursor++) if (!send({ type: "copy", text: copied[copyCursor] })) { renderBackpressure = true; renderPending = true }
}

function renderNow() {
  if (!app || renderHidden) return
  if (renderBackpressure) { renderPending = true; return }
  app.frame.redraw()
  app.settle()
  const rect = app.frame.rect
  const cells: unknown[] = []
  const rawCells = app.frame.cells
  for (let y = 0; y < rect.rows; y++) for (let x = 0; x < rect.columns; x++) {
    const i = y * rawCells.columns + x
    const cell = app.cell(x, y)
    cells.push({ ...cell, width: rawCells.widths[i] ?? 1 })
  }
  const cursor = app.frame.cursor
  const status = foreground ? "running" : background.size > 0 ? `background ${background.size}`
    : lastExitCode === null ? "ready" : lastExitCode === 0 ? "done" : `exit ${lastExitCode}${lastSignal ? ` (${lastSignal})` : ""}`
  const frame = { type: "frame", columns: rect.columns, rows: rect.rows, cells, cursor, status, running: foreground !== null, background: background.size, cwd: CWD }
  const key = JSON.stringify({ cells, cursor, status, running: frame.running, background: frame.background, columns: frame.columns, rows: frame.rows })
  if (key !== lastFrameKey) {
    lastFrameKey = key
    if (!send(frame)) { renderBackpressure = true; renderPending = true }
  }
  drainCopied()
}

function render() {
  if (!app) return
  if (renderHidden) { drainCopied(); return }
  if (renderTimer || renderBackpressure) { renderPending = true; return }
  renderTimer = setTimeout(() => { renderTimer = null; renderNow() }, 33)
  renderTimer.unref?.()
}

function view(frame: Frame) {
  const rect = frame.rect
  const commandRect = { x: rect.x, y: rect.y, columns: rect.columns, rows: 1 }
  const footerRect = { x: rect.x, y: rect.y + rect.rows - 1, columns: rect.columns, rows: 1 }
  const outputRect = { x: rect.x, y: rect.y + 1, columns: rect.columns, rows: Math.max(1, rect.rows - 2) }
  text(frame, commandRect.x, commandRect.y, "$", frame.theme.primary, commandRect)
  Input.Root(frame, {
    id: "command",
    value: command,
    placeholder: foreground ? "command is running…" : "instant command",
    onValueChange: (value: string) => { command = value },
    onSubmit: (value: string) => { runCommand(value, false) },
  }, (root) => Input.Field(root, { x: commandRect.x + 2, y: commandRect.y, columns: Math.max(1, commandRect.columns - 2), rows: 1 }))

  ScrollArea.Root(frame, {
    id: "output", lines: outputLines(outputRect.columns - 1), stickToEnd: true, scrollbar: true,
    glyphs: { scrollThumb: "█", scrollTrack: "░" }, theme: { muted: { fg: frame.theme.muted.fg } },
  }, (root) => ScrollArea.Viewport(root, outputRect))
  drawHelp(frame, footerRect, keymap.help(), { style: frame.theme.muted })
}

function runCommand(line: string, backgroundJob: boolean) {
  const commandLine = line.trim()
  if (commandLine === "") return
  if (!backgroundJob && foreground) { appendLine("[a command is still running; use Ctrl+C to cancel it]"); return }
  command = ""; lastExitCode = null; lastSignal = null
  history = [commandLine, ...history.filter((entry) => entry !== commandLine)].slice(0, MAX_COMMAND_HISTORY); historyIndex = -1; historyDraft = ""
  const jobId = backgroundJob ? nextBackgroundId++ : 0
  appendLine(`$ ${commandLine}${backgroundJob ? "  (background)" : ""}`)

  let proc: ChildProcess
  try {
    proc = spawn("bash", ["-lc", commandLine], { cwd: CWD, detached: true, stdio: ["ignore", "pipe", "pipe"],
      env: { ...process.env, NO_COLOR: "1", CLICOLOR: "0", FORCE_COLOR: "0", TERM: "dumb" } })
  } catch (error) { appendLine(`[failed to start: ${error instanceof Error ? error.message : String(error)}]`); return }

  proc.stdout?.setEncoding("utf8"); proc.stderr?.setEncoding("utf8")
  proc.stdout?.on("data", (chunk: string) => appendText(normalizeOutput(chunk)))
  proc.stderr?.on("data", (chunk: string) => appendText(normalizeOutput(chunk)))
  let procFinished = false
  proc.on("error", (error: Error) => {
    if (procFinished) return
    procFinished = true
    cancelled.delete(proc)
    if (backgroundJob) background.delete(jobId); else if (foreground === proc) foreground = null
    if (output.length > 0 && !output.endsWith("\n")) appendBounded("\n")
    appendLine(`[${backgroundJob ? `background ${jobId} ` : ""}failed: ${error.message}]`)
    if (!backgroundJob) { lastExitCode = 1; lastSignal = null }
    render()
  })
  proc.on("exit", (code: number | null, signal: NodeJS.Signals | null) => {
    if (procFinished) return
    procFinished = true
    const wasCancelled = cancelled.delete(proc)
    if (backgroundJob) background.delete(jobId); else if (foreground === proc) foreground = null
    if (output.length > 0 && !output.endsWith("\n")) appendBounded("\n")
    appendLine(wasCancelled ? "[cancelled]" : `[${backgroundJob ? `background ${jobId} ` : ""}exit ${code ?? 1}${signal ? ` (${signal})` : ""}]`)
    if (!backgroundJob) { lastExitCode = wasCancelled ? 130 : (code ?? 1); lastSignal = wasCancelled ? "SIGINT" : signal }
    render()
  })
  if (backgroundJob) background.set(jobId, proc); else foreground = proc
  render()
}

function killProcess(proc: ChildProcess | null, signal: NodeJS.Signals = "SIGTERM") {
  if (!proc || proc.killed) return
  if (proc.pid) { try { process.kill(-proc.pid, signal); return } catch { /* group is gone */ } }
  try { proc.kill(signal) } catch { /* already gone */ }
}
function cancelForeground() { if (foreground) { cancelled.add(foreground); killProcess(foreground, "SIGINT") } }
function clearOutput() { output = ""; lastExitCode = null; lastSignal = null; render() }
function historyPrevious() {
  if (history.length === 0) return false
  if (historyIndex < 0) { historyDraft = command; historyIndex = 0 } else if (historyIndex < history.length - 1) historyIndex++
  command = history[historyIndex] ?? command
  return true
}
function historyNext() {
  if (historyIndex < 0) return false
  if (historyIndex === 0) { historyIndex = -1; command = historyDraft } else { historyIndex--; command = history[historyIndex] ?? "" }
  return true
}
function killAll() {
  if (foreground) { cancelled.add(foreground); killProcess(foreground) }
  for (const proc of background.values()) { cancelled.add(proc); killProcess(proc) }
  background.clear(); foreground = null
}
function paste(value: string) { if (!app) return; app.input("\x1B[200~" + value.replace(/\x1B\[201~/g, "") + "\x1B[201~"); render() }
function press(shortcut: string) { if (app) { app.press(shortcut); render() } }
function typeText(value: string) { if (app) { app.type(value); render() } }
function click(x: number, y: number) { if (app) { app.click(Math.max(0, x | 0), Math.max(0, y | 0)); render() } }
function wheel(x: number, y: number, direction: "up" | "down") { if (app) { app.wheel(Math.max(0, x | 0), Math.max(0, y | 0), direction); render() } }
function resize(columnsValue: number, rowsValue: number) { if (!app) return; app.resize(Math.max(1, Math.floor(columnsValue) || 80), Math.max(1, Math.floor(rowsValue) || 24)); render() }
function stringPalette(value: unknown): Record<string, string> { if (!value || typeof value !== "object") return {}; const result: Record<string, string> = {}; for (const [key, entry] of Object.entries(value)) if (typeof entry === "string") result[key] = entry; return result }

function init(message: JsonMessage) {
  const columns = Math.max(1, Math.floor(Number(message.columns) || 80)); const rows = Math.max(1, Math.floor(Number(message.rows) || 24))
  app = createTestApp({
    columns, rows, mouse: true, view, keys: (key: Key, frame: Frame) => {
      if (matchesShortcut(key, "ctrl+shift+c")) { frame.copy(output); return true }
      if (matchesShortcut(key, "ctrl+b")) { runCommand(command, true); return true }
      if (matchesShortcut(key, "ctrl+c")) { if (foreground) cancelForeground(); else command = ""; render(); return true }
      if (matchesShortcut(key, "ctrl+l")) { clearOutput(); return true }
      if (matchesShortcut(key, "up")) return historyPrevious()
      if (matchesShortcut(key, "down")) return historyNext()
      return false
    }, theme: pillTheme(stringPalette(message.palette)),
    glyphs: { border: "rounded", checked: "✓", unchecked: "·", scrollThumb: "█", scrollTrack: "░", buttonStart: "", buttonEnd: "" },
    spacing: { gap: 1, padding: 1, indent: 2, columnGap: 2 },
  })
  render()
}

let inputBuffer = ""
process.stdin.setEncoding("utf8")
process.stdin.on("data", (chunk: string) => {
  inputBuffer += chunk
  let newline = inputBuffer.indexOf("\n")
  while (newline >= 0) {
    const line = inputBuffer.slice(0, newline); inputBuffer = inputBuffer.slice(newline + 1); newline = inputBuffer.indexOf("\n"); if (line.trim() === "") continue
    try {
      const message = JSON.parse(line) as JsonMessage
      switch (message.type) {
        case "init": init(message); break
        case "resize": resize(Number(message.columns), Number(message.rows)); break
        case "press": press(String(message.shortcut || "")); break
        case "type": typeText(String(message.text || "")); break
        case "input": if (app) app.input(String(message.data || "")); render(); break
        case "paste": paste(String(message.text || "")); break
        case "click": click(Number(message.x), Number(message.y)); break
        case "wheel": wheel(Number(message.x), Number(message.y), message.direction === "up" ? "up" : "down"); break
        case "cancel": cancelForeground(); render(); break
        case "clear": clearOutput(); break
        case "kill": killAll(); render(); break
        case "quit": killAll(); process.exit(0); break
        case "hide":
          renderHidden = true; renderPending = false
          if (renderTimer) { clearTimeout(renderTimer); renderTimer = null }
          break
        case "show": renderHidden = false; render(); break
        default: emitError(`unknown message type: ${String(message.type || "")}`)
      }
    } catch (error) { emitError(error instanceof Error ? error.message : String(error)) }
  }
})
process.stdout.on("drain", () => { renderBackpressure = false; if (renderPending && !renderHidden) { renderPending = false; render() } })
process.stdin.on("end", () => { killAll(); process.exit(0) })

process.on("SIGHUP", () => { killAll(); process.exit(129) })
process.on("SIGINT", () => { killAll(); process.exit(130) })
process.on("SIGTERM", () => { killAll(); process.exit(143) })
