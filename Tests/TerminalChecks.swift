import FilesTerminal
import SwiftTerm
import SwiftUI

@main
struct TerminalChecks {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await check() }
            catch { print(error); exit(1) }
            exit(0)
        }
        app.run()
    }

    @MainActor static func check() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: "Terminal ' QA " + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let session = TerminalSession(directory: root, arguments: ["-f"])
        let view = session.view as! LocalProcessTerminalView
        let panel = TerminalPanel(session: session, active: true, activate: {}, restart: {})
        let window = ShelfWindowHost(rootView: panel.frame(minWidth: 450, minHeight: 180))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 320))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        defer { window.close(); session.stop() }

        @MainActor func wait(_ label: String, _ test: () -> Bool) async throws {
            for _ in 0..<120 {
                if test() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw NSError(domain: "TerminalChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: label])
        }

        try await wait("Focus") { window.firstResponder === view }
        let pid = view.process.shellPid
        view.send(txt: "test -t 0 && test -t 1 && echo ok > tty; export TOKEN_QA=abc; stty size > before\r")
        try await wait("Working folder and PTY") { fm.fileExists(atPath: root.appending(path: "before").path) }
        let tty = try String(contentsOf: root.appending(path: "tty"), encoding: .utf8)
        precondition(tty == "ok\n")
        window.contentViewController = NSHostingController(rootView: Text("Other tab"))
        try await wait("Detach") { view.window == nil }
        precondition(session.running)
        window.contentViewController = NSHostingController(rootView: panel.frame(minWidth: 450, minHeight: 180))
        try await wait("Reattach") { view.window === window && window.firstResponder === view }
        window.setContentSize(NSSize(width: 550, height: 240))
        try await Task.sleep(for: .milliseconds(250))
        view.send(txt: "stty size > after; printf '%s' \"$TOKEN_QA\" > state\r")
        try await wait("State") { (try? String(contentsOf: root.appending(path: "state"), encoding: .utf8)) == "abc" }
        let before = try String(contentsOf: root.appending(path: "before"), encoding: .utf8)
        let after = try String(contentsOf: root.appending(path: "after"), encoding: .utf8)
        precondition(before != after && view.process.shellPid == pid)
        view.send(txt: "printf 'screen-%s' 42; sleep 40\r")
        try await wait("Rendering") { String(decoding: view.getBufferAsData(), as: UTF8.self).contains("screen-42") }
        view.send(txt: "\u{03}")
        try await Task.sleep(for: .milliseconds(200))
        view.send(txt: "exit\r")
        try await wait("Interactive exit") { session.ended }
        let missing = TerminalSession(directory: root.appending(path: "gone"), arguments: ["-f"])
        try await wait("Missing directory") { missing.ended }
        let stubborn = TerminalSession(directory: root, arguments: ["-f"])
        let other = stubborn.view as! LocalProcessTerminalView
        other.send(txt: "trap '' TERM HUP; touch ready\r")
        try await wait("Second shell") { fm.fileExists(atPath: root.appending(path: "ready").path) }
        stubborn.stop()
        try await wait("Shutdown") { !stubborn.running && TerminalSession.closing == 0 }
        let pipeline = TerminalSession(directory: root, arguments: ["-f"])
        let pipelineView = pipeline.view as! LocalProcessTerminalView
        let marker = root.appending(path: "child")
        pipelineView.send(txt: "true | /bin/sh -c 'trap \"\" HUP TERM; echo $$ > child; exec sleep 15'\r")
        try await wait("Pipeline started") { fm.fileExists(atPath: marker.path) }
        let child = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let member = pid_t(child), member > 1 else { fatalError("Missing pipeline member") }
        try await wait("Pipeline leader exited") { getpgid(member) > 1 && getsid(getpgid(member)) == -1 }
        pipeline.stop()
        pipeline.stop()
        try await wait("Pipeline shutdown") { kill(member, 0) == -1 && errno == ESRCH && TerminalSession.closing == 0 }
        let model = FilesModel(downloads: root)
        model.select(.folder(root))
        let workspace = FilesWorkspace(model)
        workspace.add()
        let tab = workspace.current
        tab.split()
        tab.selected.toggleTerminal()
        let splitSession = tab.selected.terminal!
        tab.onRight = false
        tab.split()
        precondition(tab.second == nil)
        tab.selected.toggleTerminal()
        let tabSession = tab.selected.terminal!
        workspace.close(tab)
        precondition(workspace.tabs.count == 1)
        try await wait("Close split and tab") { !splitSession.running && !tabSession.running && TerminalSession.closing == 0 }
        print("Terminal: focus, PTY, folder, reattachment, shell state, resize, rendering, interrupt, exit, missing directory and shutdown passed.")
    }
}
