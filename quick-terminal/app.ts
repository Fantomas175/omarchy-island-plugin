import { Terminal, type IBufferCell } from "@xterm/headless"
import {
  createTestApp,
  defaultTheme,
  Dialog,
  Listbox,
  text,
  type Frame,
  type Theme,
} from "tui"

const CONFIRM_ITEMS = [
  { value: "stay", label: "Stay" },
  { value: "background", label: "Keep running in background" },
  { value: "kill", label: "Fully close (kill)" },
] as const
type ConfirmChoice = (typeof CONFIRM_ITEMS)[number]["value"]
type JsonMessage = { type?: string; [key: string]: unknown }
type RenderedCell = {
  text: string
  fg: string | number
  bg: string | number
  bold: boolean
  dim: boolean
  italic: boolean
  underline: boolean
  inverse: boolean
  strikethrough: boolean
  link: string
  width: 0 | 1 | 2
}

const HOME = process.env.HOME || process.cwd()
const CWD = process.env.OMAISLAND_TERMINAL_CWD || HOME
const SHELL = process.env.SHELL || process.env.ComSpec || "/bin/bash"
const SHELL_NAME = SHELL.replace(/\\/g, "/").split("/").pop()?.toLowerCase() || "shell"

function send(message: unknown): boolean { return process.stdout.write(JSON.stringify(message) + "\n") }
function emitError(message: string) { send({ type: "error", message }) }

let term: Terminal | null = null
let shellProc: Bun.Subprocess | null = null
let renderTimer: ReturnType<typeof setTimeout> | null = null
let renderBackpressure = false
let renderPending = false
let renderHidden = false
let lastFrameKey = ""
let confirmMode = false
let confirmChoice: ConfirmChoice = "stay"
let confirmApp: ReturnType<typeof createTestApp> | null = null
let confirmPalette: Record<string, string> = {}
let columns = 80
let rows = 24

// The shell can provide its own keybindings, prompt, history, aliases and
// completion. We only describe this pill's additional shortcuts.
function pillTheme(palette: Record<string, string> = {}): Theme {
  const fg = (palette.fg || "#ffffff") as `#${string}`
  const dim = (palette.dim || "#a1a1a1") as `#${string}`
  const accent = (palette.accent || "#3291ff") as `#${string}`
  const chip = (palette.chip || "#292929") as `#${string}`
  return {
    ...defaultTheme,
    primary: { fg: accent, bold: true },
    muted: { fg: dim },
    highlight: { fg, bg: chip },
    selected: { fg: accent, bold: true },
    focusBorder: { fg: accent },
    border: { fg: dim },
    heading: { fg, bold: true },
  }
}

function renderConfirmation(frame: Frame) {
  const items = CONFIRM_ITEMS.map((item) => ({ value: item.value, label: item.label }))
  Dialog.Root(frame, { id: "escape-confirmation", open: true, title: "Close terminal?", dismissible: false }, (root) =>
    Dialog.Content(root, frame.rect, (content) => {
      const rect = content.rect
      text(content.frame, rect.x + 1, rect.y + 1, "Escape", content.frame.theme.muted, rect)
      const listRect = { x: rect.x + 1, y: rect.y + 3, columns: Math.max(1, rect.columns - 2), rows: Math.max(1, rect.rows - 5) }
      Listbox.Root(content.frame, { id: "escape-choices", items, value: confirmChoice, loop: true, spaceSelects: true, onValueChange: (value: string) => { confirmChoice = value as ConfirmChoice } }, (listRoot) =>
        Listbox.Content(listRoot, listRect),
      )
      text(content.frame, rect.x + 1, rect.y + rect.rows - 2, "Enter choose · Esc stay", content.frame.theme.muted, rect)
    }),
  )
}

function getConfirmApp() {
  if (!confirmApp) {
    confirmApp = createTestApp({ columns, rows, mouse: true, view: renderConfirmation, keys: () => false, theme: pillTheme(confirmPalette) })
  } else confirmApp.resize(columns, rows)
  return confirmApp
}

function cellColor(cell: IBufferCell, kind: "fg" | "bg"): string | number {
  const rgb = kind === "fg" ? cell.isFgRGB() : cell.isBgRGB()
  const palette = kind === "fg" ? cell.isFgPalette() : cell.isBgPalette()
  const value = kind === "fg" ? cell.getFgColor() : cell.getBgColor()
  if (rgb) {
    const hex = Math.max(0, value).toString(16).padStart(6, "0").slice(-6)
    return `#${hex}`
  }
  if (palette) return Math.max(0, Math.min(255, value))
  return "default"
}

function shellCells(): RenderedCell[] {
  if (!term) return []
  const buffer = term.buffer.active
  const cells: RenderedCell[] = []
  const reusable = buffer.getNullCell()
  const viewportY = buffer.viewportY
  for (let y = 0; y < term.rows; y++) {
    const line = buffer.getLine(viewportY + y)
    for (let x = 0; x < term.cols; x++) {
      const cell = line?.getCell(x, reusable)
      if (!cell) {
        cells.push({ text: " ", fg: "default", bg: "default", bold: false, dim: false, italic: false, underline: false, inverse: false, strikethrough: false, link: "", width: 1 })
        continue
      }
      const width = cell.getWidth() === 0 ? 0 : cell.getWidth() === 2 ? 2 : 1
      cells.push({
        text: width === 0 ? "" : (cell.getChars() || " "), fg: cellColor(cell, "fg"), bg: cellColor(cell, "bg"), bold: cell.isBold() !== 0,
        dim: cell.isDim() !== 0, italic: cell.isItalic() !== 0, underline: cell.isUnderline() !== 0, inverse: cell.isInverse() !== 0,
        strikethrough: cell.isStrikethrough() !== 0, link: "", width,
      })
    }
  }
  return cells
}

function confirmationCells(): RenderedCell[] {
  const app = getConfirmApp()
  app.frame.redraw(); app.settle()
  const rawCells = app.frame.cells
  const cells: RenderedCell[] = []
  for (let y = 0; y < app.frame.rect.rows; y++) for (let x = 0; x < app.frame.rect.columns; x++) {
    const i = y * rawCells.columns + x
    const cell = app.cell(x, y)
    const width = rawCells.widths[i] ?? 1
    cells.push({ ...cell, width: width === 0 ? 0 : width === 2 ? 2 : 1 })
  }
  return cells
}

function renderNow() {
  if (!term || renderHidden) return
  if (renderBackpressure) { renderPending = true; return }
  const cells = confirmMode ? confirmationCells() : shellCells()
  const buffer = term.buffer.active
  const status = shellProc ? (confirmMode ? "close?" : "running") : "shell exited"
  const frame = { type: "frame", columns: term.cols, rows: term.rows, cells, cursor: confirmMode ? (getConfirmApp().frame.cursor || null) : { x: buffer.cursorX, y: buffer.cursorY },
    status, running: shellProc !== null, background: 0, confirm: confirmMode, applicationCursor: term.modes.applicationCursorKeysMode, shell: SHELL_NAME, cwd: CWD }
  const key = JSON.stringify(frame)
  if (key === lastFrameKey) return
  lastFrameKey = key
  if (!send(frame)) { renderBackpressure = true; renderPending = true }
}

function render() {
  if (renderHidden) return
  if (renderTimer || renderBackpressure) { renderPending = true; return }
  renderTimer = setTimeout(() => { renderTimer = null; renderNow() }, 33)
  renderTimer.unref?.()
}

function shellWrite(data: string | Uint8Array) {
  try { shellProc?.terminal?.write(data) } catch { /* session is closing */ }
}

function shellPaste(value: string) {
  const safe = value.replace(/\x1B\[201~/g, "")
  if (term?.modes.bracketedPasteMode) shellWrite("\x1B[200~" + safe + "\x1B[201~")
  else shellWrite(safe)
}

function click(x: number, y: number) { if (confirmMode) { getConfirmApp().click(Math.max(0, x | 0), Math.max(0, y | 0)); render() } }
function wheel(x: number, y: number, direction: "up" | "down") { if (confirmMode) { getConfirmApp().wheel(Math.max(0, x | 0), Math.max(0, y | 0), direction); render() } }

function renderedScreen(): string {
  if (!term) return ""
  const buffer = term.buffer.active
  const viewportY = buffer.viewportY
  const lines: string[] = []
  for (let y = 0; y < term.rows; y++) lines.push(buffer.getLine(viewportY + y)?.translateToString(true) ?? "")
  return lines.join("\n").replace(/\n+$/, "")
}

function copyOutput() { send({ type: "copy", text: renderedScreen() }) }

function cancelConfirmation() { confirmMode = false; render() }
function openConfirmation() { confirmMode = true; confirmChoice = "stay"; render() }
function chooseConfirmation(choice: ConfirmChoice) {
  confirmMode = false
  if (choice === "background") { renderHidden = true; send({ type: "close" }); return }
  if (choice === "kill") { send({ type: "kill" }); killShell(); return }
  render()
}

function confirmationKey(shortcut: string) {
  if (shortcut === "escape") { cancelConfirmation(); return }
  if (shortcut === "enter" || shortcut === "space") { chooseConfirmation(confirmChoice); return }
  if (shortcut === "up") { confirmChoice = CONFIRM_ITEMS[(CONFIRM_ITEMS.findIndex((item) => item.value === confirmChoice) + CONFIRM_ITEMS.length - 1) % CONFIRM_ITEMS.length]!.value; render(); return }
  if (shortcut === "down") { confirmChoice = CONFIRM_ITEMS[(CONFIRM_ITEMS.findIndex((item) => item.value === confirmChoice) + 1) % CONFIRM_ITEMS.length]!.value; render(); return }
  if (shortcut === "ctrl+c") cancelConfirmation()
}

function killShell() {
  const proc = shellProc
  shellProc = null
  if (proc?.pid) { try { process.kill(-proc.pid, "SIGTERM"); } catch { try { proc.kill("SIGTERM") } catch { /* gone */ } } }
  else if (proc) { try { proc.kill("SIGTERM") } catch { /* gone */ } }
  try { proc?.terminal?.close() } catch { /* gone */ }
  render()
}

function clearTerminal() { if (term) { term.clear(); term.write("\x1B[2J\x1B[H"); render() } }

function startShell() {
  if (!term || shellProc) return
  const shell = SHELL
  const args = SHELL_NAME === "bash" ? ["-i"] : ["-l"]
  const env = { ...process.env, TERM: "xterm-256color", COLORTERM: "truecolor", SHELL: shell, COLUMNS: String(columns), LINES: String(rows), PWD: CWD }
  try {
    const proc = Bun.spawn([shell, ...args], { cwd: CWD, env, terminal: { cols: columns, rows, name: "xterm-256color", data(_terminal, data) { term?.write(data); render() } } })
    shellProc = proc
    proc.exited.then((code: number) => {
      if (shellProc !== proc) return
      shellProc = null
      send({ type: "shell-exit", code }); render()
    }).catch(() => { if (shellProc === proc) shellProc = null; render() })
  } catch (error) { emitError(error instanceof Error ? error.message : String(error)) }
}

function init(message: JsonMessage) {
  columns = Math.max(1, Math.floor(Number(message.columns) || 80)); rows = Math.max(1, Math.floor(Number(message.rows) || 24))
  confirmPalette = stringPalette(message.palette)
  term = new Terminal({ cols: columns, rows, scrollback: 5000, allowProposedApi: true, cursorBlink: true })
  term.onData((data) => shellWrite(data))
  // OSC 52 copy requests are commonly emitted by shell/TUI copy helpers.
  term.parser.registerOscHandler(52, (data: string) => {
    try {
      const payload = data.slice(data.indexOf(";") + 1)
      const text = payload === "" ? "" : Buffer.from(payload, "base64").toString("utf8")
      if (text) send({ type: "copy", text })
    } catch { /* malformed OSC 52 */ }
    return true
  })
  startShell(); render()
}

function resize(columnsValue: number, rowsValue: number) {
  columns = Math.max(1, Math.floor(columnsValue) || 80); rows = Math.max(1, Math.floor(rowsValue) || 24)
  term?.resize(columns, rows); shellProc?.terminal?.resize(columns, rows); confirmApp?.resize(columns, rows); render()
}
function stringPalette(value: unknown): Record<string, string> { if (!value || typeof value !== "object") return {}; const result: Record<string, string> = {}; for (const [key, entry] of Object.entries(value)) if (typeof entry === "string") result[key] = entry; return result }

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
        case "press": if (confirmMode) confirmationKey(String(message.shortcut || "")); break
        case "escape": if (confirmMode) cancelConfirmation(); else openConfirmation(); break
        case "input": shellWrite(String(message.data || "")); break
        case "type": shellWrite(String(message.text || message.data || "")); break
        case "paste": shellPaste(String(message.text || "")); break
        case "click": click(Number(message.x), Number(message.y)); break
        case "wheel": wheel(Number(message.x), Number(message.y), message.direction === "up" ? "up" : "down"); break
        case "cancel": shellWrite("\x03"); break
        case "clear": clearTerminal(); break
        case "copy": copyOutput(); break
        case "kill": killShell(); break
        case "quit": killShell(); process.exit(0); break
        case "hide": renderHidden = true; renderPending = false; if (renderTimer) { clearTimeout(renderTimer); renderTimer = null } break
        case "show": renderHidden = false; render(); break
        default: emitError(`unknown message type: ${String(message.type || "")}`)
      }
    } catch (error) { emitError(error instanceof Error ? error.message : String(error)) }
  }
})
process.stdout.on("drain", () => { renderBackpressure = false; if (renderPending && !renderHidden) { renderPending = false; render() } })
process.stdin.on("end", () => { killShell(); process.exit(0) })
process.on("SIGHUP", () => { killShell(); process.exit(129) })
process.on("SIGINT", () => { killShell(); process.exit(130) })
process.on("SIGTERM", () => { killShell(); process.exit(143) })
