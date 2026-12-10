const test = require("node:test")
const assert = require("node:assert/strict")
const { execFileSync, spawnSync } = require("node:child_process")
const { mkdtempSync, mkdirSync, writeFileSync, chmodSync, readFileSync } = require("node:fs")
const { tmpdir } = require("node:os")
const { join } = require("node:path")

const SCRIPT = join(__dirname, "..", "bar-widgets.sh")

// A throwaway HOME plus an omarchy-shell stub keeps the test away from the
// running desktop. The stub answers listShellConfig, records every call, and
// can be told which single widget method should succeed.
function fixture(layout, manifests) {
  const root = mkdtempSync(join(tmpdir(), "bar-widgets-"))
  const bin = join(root, "bin")
  const home = join(root, "home")
  const configHome = join(home, ".config")
  const plugins = join(configHome, "omarchy", "plugins")
  const omarchyPath = join(root, "omarchy")
  const stubLog = join(root, "calls.log")
  const configPath = join(root, "shell.json")
  for (const dir of [bin, plugins, join(omarchyPath, "shell", "plugins")])
    mkdirSync(dir, { recursive: true })
  writeFileSync(configPath, JSON.stringify({ bar: { layout } }))
  writeFileSync(stubLog, "")

  const stub = join(bin, "omarchy-shell")
  writeFileSync(stub, [
    "#!/bin/bash",
    `printf '%s\\n' "$*" >> "${stubLog}"`,
    `if [[ $1 == shell && $2 == listShellConfig ]]; then cat "${configPath}"; exit 0; fi`,
    "if [[ $1 == shell && $2 == summon ]]; then echo unknown; exit 0; fi",
    "if [[ -n ${STUB_OK_ID:-} && $1 == \"$STUB_OK_ID\" && $2 == \"${STUB_OK_METHOD:-show}\" ]]; then exit 0; fi",
    "exit 1",
    ""
  ].join("\n"))
  chmodSync(stub, 0o755)

  for (const [id, spec] of Object.entries(manifests)) {
    const dir = join(plugins, id)
    mkdirSync(dir, { recursive: true })
    writeFileSync(join(dir, "manifest.json"), JSON.stringify(spec.manifest))
    for (const [file, body] of Object.entries(spec.files))
      writeFileSync(join(dir, file), body)
  }

  return {
    env: {
      ...process.env,
      PATH: `${bin}:${process.env.PATH}`,
      HOME: home,
      XDG_CONFIG_HOME: configHome,
      OMARCHY_PATH: omarchyPath,
      STUB_LOG: stubLog
    },
    stubLog
  }
}

function widget(id, displayName, file, body, category) {
  return {
    manifest: {
      id,
      name: id,
      entryPoints: { barWidget: file },
      barWidget: category ? { displayName, category } : { displayName }
    },
    files: { [file]: body }
  }
}

const manifests = {
  "panel.plugin": widget("panel.plugin", "Panel Display", "Panel.qml", "Panel {\n}\n", "System"),
  "popup.plugin": widget("popup.plugin", "Popup Display", "BarWidget.qml", "BarWidget {\n  function open() {}\n}\n"),
  "ipc.plugin": widget("ipc.plugin", "IPC Display", "BarWidget.qml", "BarWidget {\n  ShellIpc {\n    function show() {}\n  }\n}\n"),
  "static.plugin": widget("static.plugin", "Static Display", "BarWidget.qml", "BarWidget {\n}\n")
}

test("lists bar widgets with names, categories and openability", () => {
  const out = execFileSync("bash", [SCRIPT, "list"], {
    encoding: "utf8",
    env: fixture({
      center: [{ id: "panel.plugin" }, { id: "static.plugin" }],
      right: [{ id: "popup.plugin" }, { id: "ipc.plugin" }, { id: "unknown.plugin" }]
    }, manifests).env
  })

  assert.deepEqual(out.trim().split("\n").length, 1)
  const widgets = JSON.parse(out)
  assert.deepEqual(widgets.map(w => w.id),
    ["panel.plugin", "static.plugin", "popup.plugin", "ipc.plugin", "unknown.plugin"])
  assert.deepEqual(widgets.map(w => w.interactive), [true, false, true, true, false])
  assert.equal(widgets[0].name, "Panel Display")
  assert.equal(widgets[0].category, "System")
  assert.equal(widgets[4].name, "unknown.plugin")
})

test("a widget repeated across sections is listed once", () => {
  const out = execFileSync("bash", [SCRIPT, "list"], {
    encoding: "utf8",
    env: fixture({
      center: [{ id: "panel.plugin" }],
      left: [{ id: "panel.plugin" }],
      right: [{ id: "popup.plugin" }]
    }, manifests).env
  })
  assert.deepEqual(JSON.parse(out).map(w => w.id), ["panel.plugin", "popup.plugin"])
})

test("open falls back to the widget's own show when summon cannot open it", () => {
  const f = fixture({ right: [{ id: "popup.plugin" }] }, manifests)
  const result = spawnSync("bash", [SCRIPT, "open", "popup.plugin"], {
    encoding: "utf8",
    env: { ...f.env, STUB_OK_ID: "popup.plugin", STUB_OK_METHOD: "show" }
  })
  assert.equal(result.status, 0, result.stderr)
  const calls = readFileSync(f.stubLog, "utf8")
  assert.match(calls, /^shell summon popup\.plugin$/m)
  assert.match(calls, /^popup\.plugin show$/m)
  assert.doesNotMatch(calls, /^popup\.plugin open$/m)
})

test("open walks show, open and toggle until one answers", () => {
  const f = fixture({ right: [{ id: "ipc.plugin" }] }, manifests)
  const result = spawnSync("bash", [SCRIPT, "open", "ipc.plugin"], {
    encoding: "utf8",
    env: { ...f.env, STUB_OK_ID: "ipc.plugin", STUB_OK_METHOD: "toggle" }
  })
  assert.equal(result.status, 0, result.stderr)
  const calls = readFileSync(f.stubLog, "utf8")
  assert.match(calls, /^ipc\.plugin show$/m)
  assert.match(calls, /^ipc\.plugin open$/m)
  assert.match(calls, /^ipc\.plugin toggle$/m)
})

test("open reports failure when no route answers", () => {
  const f = fixture({ right: [{ id: "static.plugin" }] }, manifests)
  const result = spawnSync("bash", [SCRIPT, "open", "static.plugin"], {
    encoding: "utf8",
    env: f.env
  })
  assert.equal(result.status, 1)
  assert.match(readFileSync(f.stubLog, "utf8"), /^shell toggle static\.plugin$/m)
})
