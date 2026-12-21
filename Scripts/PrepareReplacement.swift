import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let target = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let restart = CommandLine.arguments[2] == "true"

func localCopies() -> [NSRunningApplication] {
    let copies = NSRunningApplication.runningApplications(withBundleIdentifier: "io.taskbar.app")
        .filter { !$0.isTerminated }
    let local = copies.filter { app in
        guard let url = app.bundleURL else { fail("Could not identify a running Taskbar copy.") }
        if url.resolvingSymlinksInPath().path == target.path { return true }
        var a = stat(), b = stat()
        return stat(url.path, &a) == 0 && stat(target.path, &b) == 0 &&
            a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }
    if restart && copies.count != local.count {
        fail("Another copy of Taskbar is running. Quit it before starting the development copy.")
    }
    return local
}

let files = target.appending(path: "Contents/Helpers/Files.app")
if NSRunningApplication.runningApplications(withBundleIdentifier: "io.taskbar.files").contains(where: {
    !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == files.path
}) {
    fail("Quit Files before replacing its Taskbar bundle.")
}

let local = localCopies()
if !local.isEmpty {
    guard restart else { fail("Taskbar is running at \(target.path). Quit it first or use make dev.") }
    guard local.count == 1, let app = local.first else {
        fail("Multiple development copies are running. Quit them before retrying.")
    }
    let pid = app.processIdentifier
    FileHandle.standardError.write(Data("Quitting Taskbar (PID \(pid))…\n".utf8))
    guard app.terminate() else { fail("Could not request a normal quit. Keeping the current build.") }
    for _ in 0..<100 {
        if kill(pid, 0) != 0 && errno == ESRCH { break }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    guard kill(pid, 0) != 0 && errno == ESRCH else {
        fail("Taskbar did not exit. Keeping the current build.")
    }
    guard localCopies().isEmpty else { fail("Taskbar relaunched. Keeping the current build.") }
    print("stopped")
}
