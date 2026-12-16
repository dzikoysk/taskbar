import ServiceManagement
import SwiftUI

@MainActor
protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem(service: SMAppService.mainApp, defaults: .standard)
    private let service: any LoginService
    private let defaults: UserDefaults
    private let handled = "loginItemSetupHandled"
    var needsSetup: Bool { !defaults.bool(forKey: handled) }
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var failure: String?

    init(service: any LoginService, defaults: UserDefaults) {
        self.service = service
        self.defaults = defaults
        status = service.status
    }

    static func installed(at url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let directories = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return url.pathExtension == "app" && directories.contains {
            path.hasPrefix($0.resolvingSymlinksInPath().path + "/")
        }
    }

    func configureOnce(enable: Bool = true) {
        guard !defaults.bool(forKey: handled) else { return }
        // Never reconstruct a preference from a previous launch. The user can
        // remove an item directly in System Settings between launches.
        defaults.set(true, forKey: handled)
        refresh()
        guard enable else { return }
        // A fresh bundle can report notFound until the first registration.
        if status == .notRegistered || status == .notFound {
            setEnabled(true)
        }
    }

    func refresh() {
        let current = service.status
        if status != current {
            status = current
            failure = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(true, forKey: handled)
        refresh()
        failure = nil
        do {
            if enabled && (status == .notRegistered || status == .notFound) { try service.register() }
            if !enabled && (status == .enabled || status == .requiresApproval) { try service.unregister() }
            refresh()
            if enabled ? (status != .enabled && status != .requiresApproval) : status == .enabled {
                failure = "macOS did not apply the change. Check Login Items or try again."
            }
        } catch {
            refresh()
            failure = error.localizedDescription
        }
    }
}

struct LoginItemSettings: View {
    @ObservedObject var login = LoginItem.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Launch at login")
                Spacer()
                if login.status == .requiresApproval || login.failure != nil {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle("Launch at login", isOn: Binding(
                    get: { login.status == .enabled },
                    set: { enabled in
                        if enabled && login.status == .requiresApproval {
                            SMAppService.openSystemSettingsLoginItems()
                        } else {
                            login.setEnabled(enabled)
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if let error = login.failure {
                Text(error).foregroundStyle(.orange)
            } else if login.status == .requiresApproval {
                Text("Turn on Taskbar in System Settings → General → Login Items & Extensions.")
            }
        }
        .font(.callout)
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}
