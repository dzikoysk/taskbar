import ServiceManagement
import SwiftUI

private struct PreviewAccess: View {
    @AppStorage("previewAccessibility") private var trusted = false
    @AppStorage("previewScreenRecording") private var recording = false

    var body: some View {
        WindowAccessControls(trusted: trusted, recording: recording,
                             openAccessibility: { trusted = true },
                             openRecording: { recording = true })
    }
}

@MainActor
private final class PreviewLogin: LoginService {
    var status = SMAppService.Status.notRegistered
    func register() { status = .enabled }
    func unregister() { status = .notRegistered }
}

@main @MainActor
final class SetupPreview: NSObject, NSApplicationDelegate {
    private let suite = "io.taskbar.setup-preview." + UUID().uuidString
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = SetupPreview()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults(suiteName: suite)!
        var state = DockPreferences(edge: .bottom, autoHide: false)
        let dock = DockController(defaults: defaults) { target in
            if let target { state = target }
            return state
        }
        let login = LoginItem(service: PreviewLogin(), defaults: defaults)
        let setup = TaskbarSetup(catalog: AppCatalog(defaults: defaults), history: SetupHistory(defaults: defaults),
                                access: PreviewAccess(), dock: dock, login: login, installed: true) {
            NSApp.terminate(nil)
        }
        let host = NSHostingController(rootView: setup.defaultAppStorage(defaults))
        let panel = NSWindow(contentViewController: host)
        panel.title = "Taskbar Setup Preview · Simulated Settings"
        panel.styleMask = [.titled, .closable, .miniaturizable]
        panel.isReleasedWhenClosed = false
        window = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}
