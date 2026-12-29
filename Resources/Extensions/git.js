/// <reference path="./taskbar.d.ts" />

// /usr/bin/git is a launcher that can offer to install Apple's developer tools.
// Check the selected toolchain before using it, once per worker invocation.
let available
function hasGit() {
  if (available !== undefined) return available
  try {
    const tools = taskbar.process.run("/usr/bin/xcode-select", ["-p"])
    const path = tools.stdout.trim()
    available = tools.status === 0 && path.startsWith("/") &&
      taskbar.process.run("/bin/test", ["-x", path + "/usr/bin/git"]).status === 0
  } catch {
    available = false
  }
  return available
}

function run(dir, ...args) {
  return taskbar.process.run("/usr/bin/git", [
    "--no-optional-locks",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "core.hooksPath=/dev/null",
    "-C",
    dir,
    ...args
  ])
}

function repository(dir) {
  if (!dir || !hasGit()) return null
  const check = run(dir, "rev-parse", "--show-toplevel")
  if (check.status) return null
  const actual = check.stdout.replace(/\n$/, "")
  // macOS may expand /var or /tmp to /private when resolving the root.
  const root = /^\/(var|tmp|etc)\//.test(dir) ? actual.replace(/^\/private\//, "/") : actual
  return dir === root || dir.startsWith(root + "/") ? root : null
}

function trustedRoots() {
  const paths = JSON.parse(taskbar.storage.get("trustedRoots") ?? "[]")
  return new Set(Array.isArray(paths) ? paths : [])
}

function branchName(root) {
  const ref = run(root, "symbolic-ref", "--quiet", "--short", "HEAD")
  const head = ref.status ? run(root, "rev-parse", "--short", "HEAD") : ref
  return head.status ? "" : head.stdout.trim()
}

function gitStatus(root) {
  const result = run(
    root,
    "status",
    "--branch",
    "--porcelain=v1",
    "-z",
    "--renames",
    "--untracked-files=all",
    "--ignore-submodules=all"
  )
  if (result.status) return null
  const records = result.stdout.split("\0")
  const branch = records
    .shift()
    .slice(3)
    .replace(/^No commits yet on /, "")
    .split("...")[0]
  const changes = []
  // With -z a rename is destination NUL source NUL. The source isn't a second change.
  for (let i = 0; i < records.length && records[i]; i++) {
    const code = records[i].slice(0, 2)
    const path = records[i].slice(3)
    const from = /[RC]/.test(code) ? records[++i] : null
    changes.push({ code, path, from })
  }
  return { branch, changes }
}

const conflicts = {
  DD: "Both deleted",
  AU: "Added by us",
  UD: "Deleted by them",
  UA: "Added by them",
  DU: "Deleted by us",
  AA: "Both added",
  UU: "Both modified"
}
const labels = {
  A: "Added",
  M: "Modified",
  T: "Type changed",
  D: "Deleted",
  R: "Renamed",
  C: "Copied"
}
const colors = { A: "green", R: "blue", M: "orange", "!": "red" }
const priority = ["A", "R", "M", "!"]

function describe({ code, from }) {
  if (conflicts[code])
    return { text: "!", tooltip: "Unresolved conflict · " + conflicts[code], conflict: 1 }
  if (code === "??") return { text: "A", tooltip: "Untracked · Not staged", untracked: 1 }
  const [index, worktree] = code
  const text = code.includes("R") ? "R" : /[AC]/.test(code) ? "A" : "M"
  const parts = []
  if (labels[index]) parts.push("Staged: " + labels[index])
  if (labels[worktree]) parts.push("Unstaged: " + labels[worktree])
  return {
    text,
    tooltip: parts.join("\n") + (from ? "\nFrom: " + from : ""),
    staged: index !== " ",
    unstaged: worktree !== " "
  }
}

function decorations(root, dir, changes) {
  const marks = Object.create(null)
  const folders = new Map()
  for (const change of changes) {
    const path = root + "/" + change.path
    if (!path.startsWith(dir + "/")) continue
    const child = dir + "/" + path.slice(dir.length + 1).split("/")[0]
    const info = describe(change)
    if (path === child) {
      marks[child] = { text: info.text, color: colors[info.text], tooltip: info.tooltip }
      continue
    }
    const group = folders.get(child) ?? {
      rank: 0,
      staged: 0,
      unstaged: 0,
      untracked: 0,
      conflict: 0
    }
    group.rank = Math.max(group.rank, priority.indexOf(info.text))
    for (const key of ["staged", "unstaged", "untracked", "conflict"])
      if (info[key]) group[key]++
    folders.set(child, group)
  }
  for (const [path, group] of folders) {
    const tooltip = ["conflict", "staged", "unstaged", "untracked"]
      .filter(key => group[key])
      .map(
        key =>
          (key === "conflict" ? "Conflicts" : key[0].toUpperCase() + key.slice(1)) +
          ": " +
          group[key]
      )
      .join(" · ")
    marks[path] = { text: "•", color: colors[priority[group.rank]], tooltip }
  }
  // Leave room for actions and the branch in the worker's 128 KB response.
  let budget = 120 * 1024
  for (const [path, mark] of Object.entries(marks)) {
    const cost = encodeURIComponent(JSON.stringify({ [path]: mark })).replace(
      /%../g,
      "_"
    ).length
    if (cost > budget) delete marks[path]
    else budget -= cost
  }
  return marks
}

taskbar.extension({
  name: "Git",
  description: "Show the branch automatically. Trust a repository in Files to see changes.",
  permissions: ["storage", "files:context", "process:/usr/bin/xcode-select", "process:/bin/test", "process:/usr/bin/git", "clipboard:write"],
  settings: {
    repository: {
      type: "string",
      label: "Always trust this checkout (optional absolute path)",
      default: ""
    },
    tray: { type: "boolean", label: "Also show branch on Taskbar", default: false }
  },
  refresh: "30s",

  render() {
    const context = taskbar.files.context()
    /** @type {FilesTools} */
    const files = {}
    if (!context) return { files }
    const dir = context.directory
    const root = repository(dir)
    const pinned = taskbar.settings.repository.replace(/\/+$/, "")
    if (pinned.startsWith("/"))
      files.location = { title: pinned.split("/").pop(), path: pinned }
    if (!root) return { files }

    files.menu = [
      { id: "branch", title: "Copy Branch" },
      { id: "relative", title: "Copy Relative Path" }
    ]
    if (root !== pinned && !trustedRoots().has(root)) {
      const branch = branchName(root)
      files.toolbar = {
        id: "refresh",
        placement: "path",
        title: branch || "Git",
        icon: "arrow.triangle.branch"
      }
      if (taskbar.state.get(root) !== "dismissed") {
        files.notice = {
          text: "Always trust " + root + "? Git may run configured filters.",
          action: { id: "trust:" + root, title: "Trust Repository" },
          dismiss: { id: "dismiss:" + root, title: "Dismiss" }
        }
      } else {
        files.menu.push({ id: "trust:" + root, title: "Trust Repository" })
      }
      return { files, text: taskbar.settings.tray ? branch : "" }
    }
    if (root !== pinned)
      files.menu.push({ id: "forget:" + root, title: "Forget Repository Trust" })
    const repo = gitStatus(root)
    if (!repo)
      return {
        files: {
          ...files,
          toolbar: {
            id: "refresh",
            placement: "path",
            title: "Retry Git status",
            icon: "exclamationmark.triangle"
          }
        }
      }
    const { branch, changes } = repo
    const marks = decorations(root, dir, changes)
    const selected = marks[context.selection]
    files.decorations = marks
    files.toolbar = {
      id: "refresh",
      placement: "path",
      title: branch + (changes.length ? " · " + changes.length : ""),
      icon: "arrow.triangle.branch"
    }
    if (selected) files.preview = "Git · " + branch + " · " + selected.tooltip
    return { files, text: taskbar.settings.tray ? branch : "" }
  },

  onAction(id, path) {
    if (id === "refresh") return
    const root = repository(taskbar.files.context()?.directory)
    if (!root) return
    if (id === "trust:" + root || id === "forget:" + root) {
      const paths = trustedRoots()
      if (id === "trust:" + root) paths.add(root)
      else paths.delete(root)
      taskbar.storage.set("trustedRoots", JSON.stringify([...paths]))
      taskbar.state.set(root, null)
      return
    }
    if (id === "dismiss:" + root) taskbar.state.set(root, "dismissed")
    if (!path?.startsWith(root + "/")) return
    if (id === "relative") taskbar.clipboard.write(path.slice(root.length + 1))
    if (id === "branch") taskbar.clipboard.write(branchName(root))
  }
})
