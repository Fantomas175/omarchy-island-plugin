const test = require("node:test")
const assert = require("node:assert/strict")
const path = require("node:path")
const fs = require("node:fs")
const os = require("node:os")
const { spawnSync } = require("node:child_process")
const Launcher = require("../LauncherModel.js")

function app(id, name, extra) {
  return Object.assign({ id, name, noDisplay: false }, extra || {})
}

test("ranks a name prefix above a later substring and drops hidden apps", () => {
  const values = [
    app("org.example.TextEditor", "Text Editor"),
    app("org.example.Editor", "Editor"),
    app("org.example.Hidden", "Editor Hidden", { noDisplay: true }),
    app("org.example.Empty", ""),
    app("org.example.Calendar", "Calendar")
  ]
  assert.deepEqual(
    Launcher.rankApps(values, "editor", 10).map(entry => entry.name),
    ["Editor", "Text Editor"]
  )
})

test("matches every word, keywords and short acronyms", () => {
  const values = [
    app("org.example.FirefoxDeveloper", "Firefox Developer Edition", { keywords: ["browser", "mozilla"] }),
    app("org.example.Files", "Files", { genericName: "File Manager" })
  ]
  assert.deepEqual(Launcher.rankApps(values, "firefox browser", 5).map(e => e.name),
    ["Firefox Developer Edition"])
  assert.deepEqual(Launcher.rankApps(values, "fde", 5).map(e => e.name),
    ["Firefox Developer Edition"])
  assert.deepEqual(Launcher.rankApps(values, "manager", 5).map(e => e.name),
    ["Files"])
})

test("empty queries list apps alphabetically within the limit", () => {
  const values = [app("b", "Beta"), app("a", "Alpha"), app("c", "Gamma")]
  assert.deepEqual(Launcher.rankApps(values, "", 2).map(e => e.name), ["Alpha", "Beta"])
})

test("honors Omarchy's configured app-hide filter", () => {
  const values = [app("visible", "Files"), app("hidden", "Files Pro")]
  assert.deepEqual(Launcher.rankApps(values, "files", 10, entry => entry.id === "hidden")
    .map(entry => entry.id), ["visible"])
})

test("accepts the QML sequence DesktopEntries exposes instead of a JS Array", () => {
  // QML list properties are V4Sequence objects: indexable, with length, but
  // Array.isArray() is false. Dropping them emptied the launcher once.
  const sequence = {
    0: app("org.example.Notes", "Notes"),
    1: app("org.example.Terminal", "Terminal"),
    length: 2
  }
  assert.equal(Array.isArray(sequence), false)
  assert.deepEqual(Launcher.rankApps(sequence, "", 5).map(e => e.name), ["Notes", "Terminal"])
  assert.deepEqual(Launcher.rankApps(sequence, "term", 5).map(e => e.name), ["Terminal"])
})

test("ranks live Omarchy command-center entries by route and summary", () => {
  const commands = [
    { route: "omarchy system lock", summary: "Lock the screen", hidden: false },
    { route: "omarchy theme set", summary: "Apply a theme", args: "<name>", hidden: false },
    { route: "omarchy install app", summary: "Install a packaged app", args: "<display-name> <packages>", hidden: false },
    { route: "omarchy install camera", summary: "Configure camera support", args: "", hidden: false },
    { route: "omarchy install optional", summary: "Optional input", args: "[name]", hidden: false },
    { route: "omarchy system secret", summary: "Hidden command", hidden: true }
  ]
  assert.deepEqual(Launcher.rankCommands(commands, "lock", 5).map(c => c.route),
    ["omarchy system lock"])
  assert.deepEqual(Launcher.rankCommands(commands, "screen", 5).map(c => c.route),
    ["omarchy system lock"])
  assert.deepEqual(Launcher.rankCommands(commands, "apply theme", 5), [])
  assert.deepEqual(Launcher.rankCommands(commands, "omarchy lock", 5).map(c => c.route),
    ["omarchy system lock"])
  assert.deepEqual(Launcher.rankCommands(commands, "install", 5).map(c => c.route),
    ["omarchy install camera", "omarchy install optional"])
  assert.deepEqual(Launcher.rankCommands(commands, "secret", 5), [])
})

test("recognizes the Omarchy install menu query without matching reinstall", () => {
  assert.equal(Launcher.queryHasWord("install", "install"), true)
  assert.equal(Launcher.queryHasWord("omarchy install", "install"), true)
  assert.equal(Launcher.queryHasWord("install browser", "install"), true)
  assert.equal(Launcher.queryHasWord("reinstall", "install"), false)
})

test("routes install commands through Omarchy's default terminal", () => {
  assert.deepEqual(Launcher.commandArgv({ route: "omarchy pkg install" }),
    ["omarchy-launch-tui", "omarchy", "pkg", "install"])
  assert.deepEqual(Launcher.commandArgv({ route: "omarchy theme install" }),
    ["omarchy-launch-tui", "omarchy", "theme", "install"])
  assert.deepEqual(Launcher.commandArgv({ route: "omarchy system lock" }),
    ["omarchy", "system", "lock"])
  assert.deepEqual(Launcher.commandArgv({ route: "" }), [])
})

test("recognises explicit addresses and common domains but not file names", () => {
  assert.equal(Launcher.isUrl("https://example.com/a"), true)
  assert.equal(Launcher.isUrl("example.com"), true)
  assert.equal(Launcher.isUrl("www.example.org"), true)
  assert.equal(Launcher.isUrl("localhost:3000"), true)
  assert.equal(Launcher.isUrl("example.dev/docs"), true)
  assert.equal(Launcher.isUrl("README.md"), false)
  assert.equal(Launcher.isUrl("how to write a launcher"), false)
})

test("normalises addresses and builds a search URL", () => {
  assert.equal(Launcher.normalizeUrl("example.com"), "https://example.com")
  assert.equal(Launcher.normalizeUrl("http://example.com"), "http://example.com")
  assert.equal(Launcher.searchUrl("hello & bye"), "https://duckduckgo.com/?q=hello%20%26%20bye")
})

test("parses file search output and shortens the home prefix", () => {
  const rows = Launcher.parseFileRows(
    "f\t/home/kushal/Documents/Notes.txt\n"
    + "d\t/home/kushal/Projects/\n"
    + "f\t/home/kushal/Documents/Notes.txt\n"
    + "junk\n",
    "/home/kushal"
  )
  assert.deepEqual(rows, [
    {
      type: "f",
      path: "/home/kushal/Documents/Notes.txt",
      title: "Notes.txt",
      subtitle: "~/Documents",
      isDir: false
    },
    {
      type: "d",
      path: "/home/kushal/Projects/",
      title: "Projects",
      subtitle: "~",
      isDir: true
    }
  ])
})

test("basename, dirname and displayPath handle roots and trailing slashes", () => {
  assert.equal(Launcher.basename("/home/kushal/"), "kushal")
  assert.equal(Launcher.basename("/"), "/")
  assert.equal(Launcher.dirname("/home/kushal/file"), "/home/kushal")
  assert.equal(Launcher.dirname("/file"), "/")
  assert.equal(Launcher.dirname("file"), "")
  assert.equal(Launcher.displayPath("/home/kushal/file", "/home/kushal"), "~/file")
  assert.equal(Launcher.displayPath("/home/other/file", "/home/kushal"), "/home/other/file")
})

test("search.sh finds files and folders by name and respects the root", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "island-search-"))
  try {
    fs.mkdirSync(path.join(root, "Projects", "Notes Folder"), { recursive: true })
    fs.writeFileSync(path.join(root, "Projects", "Alpha Notes.txt"), "x")
    fs.writeFileSync(path.join(root, "README.md"), "x")

    const script = path.join(__dirname, "..", "search.sh")
    const notes = spawnSync(script, ["notes", root], { encoding: "utf8" })
    assert.equal(notes.status, 0)
    assert.match(notes.stdout, /f\t.*Alpha Notes\.txt/)
    assert.match(notes.stdout, /d\t.*Notes Folder\//)

    const readme = spawnSync(script, ["readme", root], { encoding: "utf8" })
    assert.equal(readme.status, 0)
    assert.match(readme.stdout, /f\t.*README\.md/)
    assert.doesNotMatch(readme.stdout, /Alpha Notes/)

    const none = spawnSync(script, ["definitely-not-here", root], { encoding: "utf8" })
    assert.equal(none.status, 0)
    assert.equal(none.stdout, "")
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test("search.sh hides dotfiles by default and searches inside an entered path", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "island-search-path-"))
  try {
    const downloads = path.join(root, "Downloads")
    fs.mkdirSync(path.join(downloads, "visible-folder"), { recursive: true })
    fs.writeFileSync(path.join(downloads, "report.txt"), "x")
    fs.writeFileSync(path.join(downloads, ".secret-report.txt"), "x")
    fs.writeFileSync(path.join(downloads, "visible-folder", "other-report.txt"), "x")

    const script = path.join(__dirname, "..", "search.sh")
    const ordinary = spawnSync(script, ["report", root], { encoding: "utf8" })
    assert.equal(ordinary.status, 0)
    assert.match(ordinary.stdout, /report\.txt/)
    assert.doesNotMatch(ordinary.stdout, /\.secret-report/)

    const inDownloads = spawnSync(script, [`${downloads}/report`, root], { encoding: "utf8" })
    assert.equal(inDownloads.status, 0)
    assert.match(inDownloads.stdout, new RegExp(`f\\t${downloads}/report\\.txt`))
    assert.match(inDownloads.stdout, new RegExp(`f\\t${downloads}/visible-folder/other-report\\.txt`))
    assert.doesNotMatch(inDownloads.stdout, /\.secret-report/)

    const openFolder = spawnSync(script, [downloads, root], { encoding: "utf8" })
    assert.equal(openFolder.status, 0)
    assert.match(openFolder.stdout, new RegExp(`d\\t${downloads}`))
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})
