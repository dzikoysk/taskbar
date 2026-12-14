import AppKit

@main @MainActor
final class RestartProbe: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = RestartProbe()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private func report(_ value: String) {
        let url = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("events")
        let file = try! FileHandle(forWritingTo: url)
        file.seekToEndOfFile()
        file.write(Data("\(value) \(getpid())\n".utf8))
        file.closeFile()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        report("launch")
        Task {
            await AppRestart.waitForPreviousCopy()
            report("ready")
            if CommandLine.arguments.contains("--restart-from") {
                NSApp.terminate(nil)
            } else {
                AppRestart.restart()
                AppRestart.restart()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(3) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !CommandLine.arguments.contains("--restart-from") {
            Thread.sleep(forTimeInterval: 2)
        }
        report("stop")
    }
}
