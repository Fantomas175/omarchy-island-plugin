import { Terminal, type IBufferCell } from "@xterm/headless"
import {
  createTestApp,
  defaultTheme,
  drawBox,
  Listbox,
  paint,
  text,
  widthOf,
  type Frame,
  type Theme,
} from "tui"
import { readFileSync } from "node:fs"

// The renderer is deliberately quiet: the QML side only ever receives what
// changed. Full-grid JSON was the quick terminal's slow path, so a frame is a
// handful of rich-text rows plus background runs, and unchanged rows are not
// sent at all.

const CONFIRM_ITEMS = [
  { value: "stay", label: "Stay", hint: "enter", icon: "›", tone: "normal" },
  { value: "background", label: "Keep running in background", hint: "b", icon: "›", tone: "normal" },
  { value: "kill", label: "Fully close (kill)", hint: "k", icon: "›", tone: "danger" },
] as const
type ConfirmChoice = (typeof CONFIRM_ITEMS)[number]["value"]
type JsonMessage = { type?: string; [key: string]: unknown }
type BgRun = { x: number; w: number; c: string }
type LinePayload = { y: number; t: string; h: string; b: BgRun[] }
type Hex = `#${string}`
type CellStyle = {
  fg: Hex
  bg: Hex
  bold: boolean
  italic: boolean
  underline: boolean
  strike: boolean
}
type RenderCell = { text: string; width: 0 | 1 | 2; style: CellStyle }

const HOME = process.env.HOME || process.cwd()
const CWD = process.env.OMAISLAND_TERMINAL_CWD || HOME
const SHELL = process.env.SHELL || process.env.ComSpec || "/bin/bash"
const SHELL_NAME = SHELL.replace(/\\/g, "/").split("/").pop()?.toLowerCase() || "shell"

const BASIC_COLORS = [
  "#000000", "#cd3131", "#0dbc79", "#e5e510", "#2472c8", "#bc3fbc", "#11a8cd", "#e5e5e5",
  "#666666", "#f14c4c", "#23d18b", "#f5f543", "#3b8eea", "#d670d6", "#29b8db", "#ffffff",
]

function send(message: unknown): boolean { return process.stdout.write(JSON.stringify(message) + "\n") }
function emitError(message: string) { send({ type: "error", message }) }

let term: Terminal | null = null
let shellProc: Bun.Subprocess | null = null
let renderTimer: ReturnType<typeof setTimeout> | null = null
let renderBackpressure = false
let renderPending = false
let renderHidden = false
let confirmMode = false
let confirmChoice: ConfirmChoice = "stay"
let confirmApp: ReturnType<typeof createTestApp> | null = null
let columns = 80
let rows = 24
let palette: Record<string, string> = {}

// One recent signature per row: unchanged rows are not serialised again.
let rowSignatures: string[] = []
let lastMeta = ""
let forceFull = true

// Background-session watchdog. While the pill is hidden, poll the shell's
// children so the collapsed pill can show that work is still going on.
let pulseTimer: ReturnType<typeof setInterval> | null = null
let runningSince = 0

const EMPTY_STYLE: CellStyle = {
  fg: "#ffffff", bg: "#000000", bold: false, italic: false, underline: false, strike: false,
}

function themeFg(): Hex { return (palette.fg || "#ffffff") as Hex }
function themeBg(): Hex { return (palette.bg || "#000000") as Hex }
function themeDim(): Hex { return (palette.dim || "#a1a1a1") as Hex }
function themeAccent(): Hex { return (palette.accent || "#3291ff") as Hex }
function themeChip(): Hex { return (palette.chip || "#292929") as Hex }
function themeSuccess(): Hex { return (palette.success || "#23d18b") as Hex }
function themeUrgent(): Hex { return (palette.urgent || "#f14c4c") as Hex }
function themeOrange(): Hex { return (palette.orange || "#f5a623") as Hex }

function paletteColor(index: number): Hex {
  const n = Math.max(0, Math.min(255, Math.floor(Number(index) || 0)))
  if (n < 16) return BASIC_COLORS[n]! as Hex
  if (n < 232) {
    const value = n - 16
    const component = (level: number) => level === 0 ? 0 : 55 + level * 40
    const hex = (part: number) => part.toString(16).padStart(2, "0")
    return ("#" + hex(component(Math.floor(value / 36))) + hex(component(Math.floor((value % 36) / 6))) + hex(component(value % 6))) as Hex
  }
  const gray = Math.round(8 + (n - 232) * 10).toString(16).padStart(2, "0")
  return ("#" + gray + gray + gray) as Hex
}

function parseHex(value: string): [number, number, number] {
  const raw = value.replace("#", "")
  if (raw.length >= 6) return [parseInt(raw.slice(0, 2), 16), parseInt(raw.slice(2, 4), 16), parseInt(raw.slice(4, 6), 16)]
  return [255, 255, 255]
}

function mixColor(value: string, other: string, amount: number): Hex {
  const a = parseHex(value)
  const b = parseHex(other)
  const t = Math.max(0, Math.min(1, amount))
  const hex = (n: number) => Math.round(n).toString(16).padStart(2, "0")
  return ("#" + hex(a[0] * (1 - t) + b[0] * t) + hex(a[1] * (1 - t) + b[1] * t) + hex(a[2] * (1 - t) + b[2] * t)) as Hex
}

function resolveColor(value: string | number, fallback: Hex): Hex {
  if (typeof value === "number") return paletteColor(value)
  if (value === "default" || value === "") return fallback
  if (value[0] === "#") return (value.length === 9 ? "#" + value.slice(3) : value) as Hex
  return value as Hex
}

function cellColor(cell: IBufferCell, kind: "fg" | "bg"): Hex {
  const rgb = kind === "fg" ? cell.isFgRGB() : cell.isBgRGB()
  const isPalette = kind === "fg" ? cell.isFgPalette() : cell.isBgPalette()
  const value = kind === "fg" ? cell.getFgColor() : cell.getBgColor()
  if (rgb) return ("#" + Math.max(0, value).toString(16).padStart(6, "0").slice(-6)) as Hex
  if (isPalette) return paletteColor(value)
  return kind === "fg" ? themeFg() : themeBg()
}

function normalizeCell(cell: IBufferCell): RenderCell {
  const fg = cellColor(cell, "fg")
  const bg = cellColor(cell, "bg")
  const inverse = cell.isInverse() !== 0
  let effectiveFg = inverse ? bg : fg
  const effectiveBg = inverse ? fg : bg
  if (cell.isDim() !== 0) effectiveFg = mixColor(effectiveFg, effectiveBg, 0.55)
  const width = cell.getWidth() === 0 ? 0 : cell.getWidth() === 2 ? 2 : 1
  return {
    text: width === 0 ? "" : (cell.getChars() || " "),
    width,
    style: {
      fg: effectiveFg,
      bg: effectiveBg,
      bold: cell.isBold() !== 0,
      italic: cell.isItalic() !== 0,
      underline: cell.isUnderline() !== 0,
      strike: cell.isStrikethrough() !== 0,
    },
  }
}

function sameStyle(a: CellStyle, b: CellStyle): boolean {
  return a.fg === b.fg && a.bg === b.bg && a.bold === b.bold && a.italic === b.italic
    && a.underline === b.underline && a.strike === b.strike
}

function escapeHtml(value: string): string {
  let out = ""
  for (const char of value) {
    if (char === "&") out += "&amp;"
    else if (char === "<") out += "&lt;"
    else if (char === ">") out += "&gt;"
    else if (char === " ") out += "\u00a0"
    else out += char
  }
  return out
}

function spanHtml(value: string, style: CellStyle): string {
  let inner = escapeHtml(value)
  if (style.strike) inner = "<s>" + inner + "</s>"
  if (style.underline) inner = "<u>" + inner + "</u>"
  if (style.italic) inner = "<i>" + inner + "</i>"
  if (style.bold) inner = "<b>" + inner + "</b>"
  return '<font color="' + style.fg + '">' + inner + "</font>"
}

function lineFromCells(cells: RenderCell[], totalColumns: number, y: number): LinePayload {
  let last = totalColumns - 1
  while (last >= 0) {
    const cell = cells[last]
    if (cell && (cell.text.trim() !== "" || cell.style.bg !== themeBg())) break
    last--
  }
  let html = ""
  let plain = ""
  const backgrounds: BgRun[] = []
  let current: CellStyle | null = null
  let run = ""
  const flush = () => {
    if (current && run !== "") { html += spanHtml(run, current); plain += run; run = "" }
  }
  for (let x = 0; x <= last; x++) {
    const cell = cells[x] ?? { text: " ", width: 1 as const, style: EMPTY_STYLE }
    if (cell.width === 0) continue
    if (!current || !sameStyle(current, cell.style)) { flush(); current = cell.style }
    run += cell.text || " "
    if (cell.style.bg !== themeBg()) {
      const previous = backgrounds[backgrounds.length - 1]
      if (previous && previous.c === cell.style.bg && previous.x + previous.w === x) previous.w++
      else backgrounds.push({ x, w: 1, c: cell.style.bg })
    }
  }
  flush()
  return { y, t: plain, h: html, b: backgrounds }
}

function bufferLine(y: number): RenderCell[] {
  const cells: RenderCell[] = []
  if (!term) return cells
  const buffer = term.buffer.active
  const line = buffer.getLine(buffer.viewportY + y)
  const reusable = buffer.getNullCell()
  for (let x = 0; x < term.cols; x++) {
    const cell = line?.getCell(x, reusable)
    cells.push(cell ? normalizeCell(cell) : { text: " ", width: 1 as const, style: EMPTY_STYLE })
  }
  return cells
}

function fullRow(y: number): LinePayload { return lineFromCells(bufferLine(y), term?.cols ?? columns, y) }

function dirtyRows(force: boolean): LinePayload[] {
  if (!term) return []
  const list: LinePayload[] = []
  for (let y = 0; y < term.rows; y++) {
    const payload = fullRow(y)
    const signature = payload.h + "|" + payload.b.map((run) => run.x + ":" + run.w + ":" + run.c).join(",")
    if (force || signature !== rowSignatures[y]) { rowSignatures[y] = signature; list.push(payload) }
  }
  return list
}

// ---- tui confirmation panel ------------------------------------------------

function pillTheme(): Theme {
  return {
    ...defaultTheme,
    primary: { fg: themeAccent(), bold: true },
    muted: { fg: themeDim() },
    highlight: { fg: themeFg(), bg: mixColor(themeChip(), themeFg(), 0.10), bold: true },
    selected: { fg: themeAccent(), bold: true },
    focusBorder: { fg: themeAccent() },
    border: { fg: mixColor(themeDim(), themeBg(), 0.35) },
    heading: { fg: themeFg(), bold: true },
    destructive: { fg: themeUrgent(), bold: true },
    warning: { fg: themeOrange() },
    success: { fg: themeSuccess() },
  }
}

function panelSize() {
  const width = Math.max(18, Math.min(64, columns - 2))
  const height = Math.max(6, Math.min(13, rows))
  return { width, height, x: Math.floor((columns - width) / 2), y: Math.floor((rows - height) / 2) }
}

function processSnapshot(): { running: boolean; commands: string[] } {
  const proc = shellProc
  if (!proc?.pid) return { running: false, commands: [] }
  const stat = readStat(proc.pid)
  const commands: string[] = []
  let cursor = [proc.pid]
  for (let depth = 0; depth < 4 && commands.length < 6; depth++) {
    const next: number[] = []
    for (const pid of cursor) {
      for (const child of childPids(pid)) {
        const name = comm(child)
        if (name && !commands.includes(name)) commands.push(name)
        next.push(child)
      }
    }
    cursor = next
    if (cursor.length === 0) break
  }
  if (stat && stat.tpgid > 0 && stat.tpgid !== stat.pgrp) {
    const name = comm(stat.tpgid)
    if (name && !commands.includes(name)) commands.unshift(name)
  }
  return { running: commands.length > 0, commands }
}

function readStat(pid: number): { pgrp: number; tpgid: number } | null {
  try {
    const value = readFileSync(`/proc/${pid}/stat`, "utf8")
    const rest = value.slice(value.lastIndexOf(")") + 2).split(" ")
    return { pgrp: Number(rest[2]) || 0, tpgid: Number(rest[5]) || 0 }
  } catch { return null }
}

function childPids(pid: number): number[] {
  try {
    const value = readFileSync(`/proc/${pid}/task/${pid}/children`, "utf8").trim()
    return value === "" ? [] : value.split(/\s+/).map(Number).filter((value) => value > 0)
  } catch { return [] }
}

function comm(pid: number): string {
  try { return readFileSync(`/proc/${pid}/comm`, "utf8").trim() } catch { return "" }
}

function renderPanel(frame: Frame) {
  const rect = frame.rect
  paint(frame, rect, { bg: themeChip() })
  const inner = drawBox(frame.cells, rect, {
    border: "rounded",
    style: frame.styles.style({ fg: mixColor(themeDim(), themeBg(), 0.25) }),
    title: " Close terminal? ",
    titleStyle: frame.styles.style({ fg: themeAccent(), bold: true }),
  })

  const info = processSnapshot()
  const cwdLabel = CWD.startsWith(HOME) ? "~" + CWD.slice(HOME.length) : CWD
  const status = info.running
    ? "● " + info.commands.slice(0, 3).join(" · ") + " · running"
    : "● shell idle · " + SHELL_NAME
  const seconds = runningSince > 0 ? Math.max(0, Math.floor((Date.now() - runningSince) / 1000)) : 0
  const elapsed = info.running && seconds > 0 ? " · " + formatElapsed(seconds) : ""
  const compact = inner.rows < 10
  if (!compact) {
    text(frame, inner.x + 2, inner.y + 1, SHELL_NAME + "  " + cwdLabel, { fg: themeFg() }, inner)
    text(frame, inner.x + 2, inner.y + 2, status + elapsed, { fg: info.running ? themeSuccess() : themeDim() }, inner)
  }

  const itemY = compact ? inner.y + 1 : inner.y + 4
  Listbox.Root(
    frame,
    {
      id: "escape-choices",
      items: CONFIRM_ITEMS.map((item) => ({ value: item.value, label: item.label })),
      value: confirmChoice,
      loop: true,
      autoFocus: true,
      onValueChange: (value: string) => { confirmChoice = value as ConfirmChoice },
    },
    (root) => {
      Listbox.Content(root, { x: inner.x + 1, y: itemY, columns: inner.columns - 2, rows: CONFIRM_ITEMS.length }, (content) => {
        CONFIRM_ITEMS.forEach((item, index) => {
          Listbox.Item(content, { x: inner.x + 1, y: itemY + index, columns: inner.columns - 2, rows: 1 }, (part) => {
            const active = content.api.current() === item.value
            const danger = item.tone === "danger"
            if (active) paint(part.frame, part.rect, { bg: mixColor(themeChip(), themeFg(), 0.12) })
            text(part.frame, part.rect.x + 1, part.rect.y, active ? "▸" : " ", { fg: themeAccent() }, part.rect)
            text(part.frame, part.rect.x + 3, part.rect.y, item.label, {
              fg: danger ? themeUrgent() : (active ? themeFg() : themeDim()),
              bold: active,
            }, part.rect)
            const hint = "[" + item.hint + "]"
            text(part.frame, part.rect.x + part.rect.columns - widthOf(hint) - 1, part.rect.y, hint, { fg: themeDim() }, part.rect)
          }, { value: item.value, label: item.label })
        })
      })
    },
  )

  text(frame, inner.x + 2, inner.y + inner.rows - 1, "↑↓ move  ·  enter choose  ·  esc back", { fg: themeDim() }, inner)
}

function formatElapsed(seconds: number): string {
  if (seconds < 60) return seconds + "s"
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return minutes + "m " + (seconds % 60) + "s"
  return Math.floor(minutes / 60) + "h " + (minutes % 60) + "m"
}

function getConfirmApp() {
  const size = panelSize()
  if (!confirmApp) confirmApp = createTestApp({
    columns: size.width,
    rows: size.height,
    mouse: true,
    view: renderPanel,
    keys: () => false,
    theme: pillTheme(),
    background: themeBg(),
  })
  else confirmApp.resize(size.width, size.height)
  return confirmApp
}

function confirmationRows(): LinePayload[] {
  const app = getConfirmApp()
  app.frame.redraw()
  app.settle()
  const raw = app.frame.cells
  const size = panelSize()
  const list: LinePayload[] = []
  for (let y = 0; y < size.height; y++) {
    const cells: RenderCell[] = []
    for (let x = 0; x < size.width; x++) {
      const index = y * size.width + x
      const cell = app.cell(x, y)
      const width = raw.widths[index] ?? 1
      const bg = resolveColor(cell.bg, themeBg())
      const fg = resolveColor(cell.fg, themeFg())
      let textValue = width === 0 ? "" : (cell.text || " ")
      const style: CellStyle = {
        fg: cell.inverse ? bg : fg,
        bg: cell.inverse ? fg : bg,
        bold: cell.bold,
        italic: cell.italic,
        underline: cell.underline,
        strike: cell.strikethrough,
      }
      if (cell.dim) style.fg = mixColor(style.fg, style.bg, 0.55)
      cells.push({ text: textValue, width: width === 0 ? 0 : width === 2 ? 2 : 1, style })
    }
    list.push(lineFromCells(cells, size.width, y))
  }
  return list
}

// ---- Frame transport -------------------------------------------------------

function renderedScreen(): string {
  if (!term) return ""
  const lines: string[] = []
  const buffer = term.buffer.active
  for (let y = 0; y < term.rows; y++) lines.push(buffer.getLine(buffer.viewportY + y)?.translateToString(true) ?? "")
  return lines.join("\n").replace(/\n+$/, "")
}

function copyOutput() { send({ type: "copy", text: renderedScreen() }) }

function statusText() { return shellProc ? (confirmMode ? "close?" : "running") : "shell exited" }

function renderNow() {
  if (!term || renderHidden) return
  if (renderBackpressure) { renderPending = true; return }
  const buffer = term.buffer.active
  const size = term.cols + "x" + term.rows
  const meta = size + "|" + buffer.cursorX + "," + buffer.cursorY + "|" + statusText() + "|" + (shellProc !== null) + "|" + confirmMode + "|" + term.modes.applicationCursorKeysMode
  if (confirmMode) {
    const panel = panelSize()
    const key = meta + "|" + confirmChoice
    if (!forceFull && key === lastMeta) return
    lastMeta = key
    forceFull = false
    send({
      type: "frame", columns: term.cols, rows: term.rows, cursor: getConfirmApp().frame.cursor || null,
      status: "close?", running: shellProc !== null, background: 0, confirm: true,
      applicationCursor: term.modes.applicationCursorKeysMode, shell: SHELL_NAME, cwd: CWD,
      full: false, lines: [], dimmed: true,
      overlay: { x: panel.x, y: panel.y, columns: panel.width, rows: panel.height, background: themeChip(), lines: confirmationRows() },
    })
    return
  }
  const lines = dirtyRows(forceFull)
  if (!forceFull && lines.length === 0 && meta === lastMeta) return
  lastMeta = meta
  const wasFull = forceFull
  forceFull = false
  send({
    type: "frame", columns: term.cols, rows: term.rows, cursor: { x: buffer.cursorX, y: buffer.cursorY },
    status: statusText(), running: shellProc !== null, background: 0, confirm: false,
    applicationCursor: term.modes.applicationCursorKeysMode, shell: SHELL_NAME, cwd: CWD,
    full: wasFull, lines, dimmed: false, overlay: null,
  })
}

function render() {
  if (renderHidden) return
  if (renderTimer || renderBackpressure) { renderPending = true; return }
  // xterm parses asynchronously. Wait a blink of an eye, coalesce a burst of
  // PTY chunks, then draw once.
  renderTimer = setTimeout(() => { renderTimer = null; renderNow() }, 8)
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

function click(x: number, y: number) {
  if (confirmMode) {
    const panel = panelSize()
    getConfirmApp().click(Math.max(0, (x | 0) - panel.x), Math.max(0, (y | 0) - panel.y))
    forceFull = true
    render()
  }
}
function wheel(x: number, y: number, direction: "up" | "down") {
  if (confirmMode) {
    const panel = panelSize()
    getConfirmApp().wheel(Math.max(0, (x | 0) - panel.x), Math.max(0, (y | 0) - panel.y), direction)
    forceFull = true
    render()
  }
}

function cancelConfirmation() { confirmMode = false; forceFull = true; rowSignatures = []; render() }
function openConfirmation() {
  confirmMode = true; confirmChoice = "stay"
  const info = processSnapshot()
  if (info.running && runningSince === 0) runningSince = Date.now()
  forceFull = true
  render()
}
function chooseConfirmation(choice: ConfirmChoice) {
  confirmMode = false
  forceFull = true
  if (choice === "background") {
    const info = processSnapshot()
    renderHidden = true
    send({ type: "close", running: info.running, commands: info.commands })
    startPulse()
    return
  }
  if (choice === "kill") { send({ type: "kill" }); killShell(); return }
  rowSignatures = []
  render()
}

function confirmationKey(shortcut: string) {
  if (shortcut === "escape") { cancelConfirmation(); return }
  if (shortcut === "enter" || shortcut === "space") { chooseConfirmation(confirmChoice); return }
  if (shortcut === "b") { chooseConfirmation("background"); return }
  if (shortcut === "k") { chooseConfirmation("kill"); return }
  if (shortcut === "s") { chooseConfirmation("stay"); return }
  if (shortcut === "up") { confirmChoice = CONFIRM_ITEMS[(CONFIRM_ITEMS.findIndex((item) => item.value === confirmChoice) + CONFIRM_ITEMS.length - 1) % CONFIRM_ITEMS.length]!.value; render(); return }
  if (shortcut === "down") { confirmChoice = CONFIRM_ITEMS[(CONFIRM_ITEMS.findIndex((item) => item.value === confirmChoice) + 1) % CONFIRM_ITEMS.length]!.value; render(); return }
  if (shortcut === "ctrl+c") cancelConfirmation()
}

function killShell() {
  const proc = shellProc
  shellProc = null
  if (proc?.pid) { try { process.kill(-proc.pid, "SIGTERM") } catch { try { proc.kill("SIGTERM") } catch { /* gone */ } } }
  else if (proc) { try { proc.kill("SIGTERM") } catch { /* gone */ } }
  try { proc?.terminal?.close() } catch { /* gone */ }
  stopPulse()
  runningSince = 0
  render()
}

function clearTerminal() {
  if (term) { term.clear(); term.write("\x1B[2J\x1B[H", () => { forceFull = true; rowSignatures = []; render() }) }
}

function startShell() {
  if (!term || shellProc) return
  const args = SHELL_NAME === "bash" ? ["-i"] : ["-l"]
  const env = { ...process.env, TERM: "xterm-256color", COLORTERM: "truecolor", SHELL, COLUMNS: String(columns), LINES: String(rows), PWD: CWD }
  try {
    const proc = Bun.spawn([SHELL, ...args], {
      cwd: CWD, env,
      terminal: {
        cols: columns, rows, name: "xterm-256color",
        data(_terminal, data) { term?.write(data, () => render()) },
      },
    })
    shellProc = proc
    proc.exited.then((code: number) => {
      if (shellProc !== proc) return
      shellProc = null
      stopPulse()
      send({ type: "shell-exit", code }); forceFull = true; rowSignatures = []; render()
    }).catch(() => { if (shellProc === proc) shellProc = null; stopPulse(); render() })
  } catch (error) { emitError(error instanceof Error ? error.message : String(error)) }
}

function init(message: JsonMessage) {
  columns = Math.max(1, Math.floor(Number(message.columns) || 80))
  rows = Math.max(1, Math.floor(Number(message.rows) || 24))
  palette = stringPalette(message.palette)
  term = new Terminal({ cols: columns, rows, scrollback: 5000, allowProposedApi: true, cursorBlink: true })
  term.onData((data) => shellWrite(data))
  term.parser.registerOscHandler(52, (data: string) => {
    try {
      const payload = data.slice(data.indexOf(";") + 1)
      const copied = payload === "" ? "" : Buffer.from(payload, "base64").toString("utf8")
      if (copied) send({ type: "copy", text: copied })
    } catch { /* malformed OSC 52 */ }
    return true
  })
  forceFull = true
  rowSignatures = []
  startShell()
  render()
}

function resize(columnsValue: number, rowsValue: number) {
  columns = Math.max(1, Math.floor(columnsValue) || 80)
  rows = Math.max(1, Math.floor(rowsValue) || 24)
  term?.resize(columns, rows)
  shellProc?.terminal?.resize(columns, rows)
  confirmApp?.resize(panelSize().width, panelSize().height)
  forceFull = true
  rowSignatures = []
  render()
}

function showTerminal() {
  stopPulse()
  renderHidden = false
  if (!shellProc) startShell()
  forceFull = true
  rowSignatures = []
  render()
}

// ---- Hidden-session heartbeat ---------------------------------------------

function pollHidden() {
  if (renderHidden === false) return
  if (!shellProc) {
    stopPulse()
    send({ type: "status", alive: false, running: false, commands: [], elapsed: 0 })
    return
  }
  const info = processSnapshot()
  if (info.running && runningSince === 0) runningSince = Date.now()
  if (!info.running) runningSince = 0
  send({
    type: "status",
    alive: shellProc !== null,
    running: info.running,
    commands: info.commands,
    elapsed: runningSince > 0 ? Math.floor((Date.now() - runningSince) / 1000) : 0,
  })
}

function startPulse() {
  if (pulseTimer) return
  pollHidden()
  pulseTimer = setInterval(pollHidden, 1200)
  pulseTimer.unref?.()
}

function stopPulse() {
  if (pulseTimer) { clearInterval(pulseTimer); pulseTimer = null }
}

function stringPalette(value: unknown): Record<string, string> {
  if (!value || typeof value !== "object") return {}
  const result: Record<string, string> = {}
  for (const [key, entry] of Object.entries(value)) if (typeof entry === "string") result[key] = entry
  return result
}

let inputBuffer = ""
process.stdin.setEncoding("utf8")
process.stdin.on("data", (chunk: string) => {
  inputBuffer += chunk
  let newline = inputBuffer.indexOf("\n")
  while (newline >= 0) {
    const line = inputBuffer.slice(0, newline)
    inputBuffer = inputBuffer.slice(newline + 1)
    newline = inputBuffer.indexOf("\n")
    if (line.trim() === "") continue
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
        case "hide": renderHidden = true; renderPending = false; if (renderTimer) { clearTimeout(renderTimer); renderTimer = null }; startPulse(); break
        case "show": showTerminal(); break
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
