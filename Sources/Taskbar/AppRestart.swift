import AppKit

@MainActor
enum AppRestart {
    private static var pending = false

    static func restart() {
        guard !pending else { return }
        pending = true
        Task {
            do {
                let url = Bundle.main.bundleURL
                guard url.pathExtension == "app" else { throw CocoaError(.fileNoSuchFile) }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.activates = false
                configuration.arguments = ["--restart-from", String(getpid())]
                let replacement = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                guard replacement.processIdentifier != getpid(), !replacement.isTerminated else {
                    throw CocoaError(.executableLoad)
                }
                NSApp.terminate(nil)
            } catch {
                pending = false
                let alert = NSAlert()
                alert.messageText = "Couldn’t restart Taskbar"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    // Let Launch Services finish launching us before waiting. The old copy
    // needs that acknowledgement to quit and release its shortcuts and mixer.
    static func waitForPreviousCopy() async {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == "--restart-from",
              let pid = pid_t(arguments[2]), pid > 0, pid != getpid(),
              let previous = NSRunningApplication(processIdentifier: pid),
              previous.bundleIdentifier == Bundle.main.bundleIdentifier else { return }
        while kill(pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
