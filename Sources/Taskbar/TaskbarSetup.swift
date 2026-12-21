import SwiftUI
import ServiceManagement

// Only a transition from working to unavailable warrants a reminder.
// A first launch, a skipped request and a previous denial all stay quiet.
struct PermissionHistory {
    let defaults: UserDefaults

    @discardableResult
    func record(accessibility: Bool, recording: Bool, previews: Bool, calendar: Bool, events: Bool,
                atLaunch: Bool) -> Bool {
        let key = "permissionGrants"
        let previous = Set(defaults.stringArray(forKey: key) ?? [])
        var granted = Set<String>()
        if accessibility { granted.insert("accessibility") }
        if previews && recording { granted.insert("recording") }
        if events && calendar { granted.insert("calendar") }
        // Keep losses pending until the next launch, even if the app quits after revocation.
        if !atLaunch { granted.formUnion(previous) }
        if !previews { granted.remove("recording") }
        if !events { granted.remove("calendar") }
        if granted != previous { defaults.set(granted.sorted(), forKey: key) }
        let lost = previous.subtracting(granted)
        return lost.contains("accessibility") || (previews && lost.contains("recording"))
            || (events && lost.contains("calendar"))
    }
}

enum SetupStep: String, CaseIterable {
    case access, dock, appearance, files, login

    var title: String {
        switch self {
        case .access: "Permissions"
        case .dock: "Make room for Taskbar"
        case .appearance: "Choose your look"
        case .files: "Choose how folders open"
        case .login: "Launch at login"
        }
    }

    var symbol: String {
        switch self {
        case .access: "macwindow.on.rectangle"
        case .dock: "dock.rectangle"
        case .appearance: "paintpalette"
        case .files: "folder"
        case .login: "power"
        }
    }
}

enum SetupFlow: Equatable {
    case full, permissions, updates([SetupStep])

    var steps: [SetupStep] {
        switch self {
        case .full: SetupStep.allCases
        case .permissions: [.access]
        case .updates(let pending): pending
        }
    }

    var title: String {
        switch self {
        case .full: "Set Up Taskbar"
        case .permissions: "Taskbar Permissions"
        case .updates: "New in Taskbar"
        }
    }
}

struct SetupHistory {
    let defaults: UserDefaults
    private let key = "reviewedSetupFeatures"

    // Opt in by step, independent of release numbers. An explicit false is a choice too.
    private let features: [SetupStep: [String]] = [
        .files: [FileRouting.enabledKey, FileRouting.buttonKey, FileRouting.expandKey, FileRouting.extensionsKey]
    ]

    func launch(installed: Bool, needsSetup: Bool, lostAccess: Bool) -> SetupFlow? {
        if installed && needsSetup { return .full }
        if lostAccess { return .permissions }
        guard installed else { return nil }
        let reviewed = Set(defaults.stringArray(forKey: key) ?? [])
        let pending = SetupStep.allCases.filter { step in
            guard let keys = features[step], !reviewed.contains(step.rawValue) else { return false }
            return keys.allSatisfy { defaults.object(forKey: $0) == nil }
        }
        return pending.isEmpty ? nil : .updates(pending)
    }

    func acknowledge(_ steps: [SetupStep]) {
        let previous = Set(defaults.stringArray(forKey: key) ?? [])
        let next = previous.union(steps.filter { features[$0] != nil }.map(\.rawValue))
        if next != previous { defaults.set(next.sorted(), forKey: key) }
    }
}

struct TaskbarSetup<Access: View>: View {
    @ObservedObject var catalog: AppCatalog
    var history = SetupHistory(defaults: .standard)
    let access: Access
    @ObservedObject var dock: DockController
    @ObservedObject var login = LoginItem.shared
    var installed = LoginItem.installed(at: Bundle.main.bundleURL)
    var flow: SetupFlow = .full
    let close: () -> Void
    @State private var index = 0
    private var step: SetupStep { flow.steps[index] }
    private var last: Bool { index == flow.steps.count - 1 }
    @State private var enableLogin = true
    @AppStorage(BarLayout.positionKey) private var position = BarLayout.Position.bottom

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(systemName: step.symbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 50, height: 50)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text(flow == .permissions ? "Previously granted access changed" : flow.steps.count == 1 ? flow.title : "Step \(index + 1) of \(flow.steps.count)").foregroundStyle(.secondary)
                    Text(step.title).font(.title.bold())
                }
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<(flow.steps.count == 1 ? 0 : flow.steps.count), id: \.self) { item in
                        Capsule().fill(item <= index ? Color.accentColor : Color.secondary.opacity(0.2))
                            .frame(width: 24, height: 5)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.bottom, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch step {
                    case .access:
                        access
                        Text("You can continue without previews and change permissions later in Settings → Access.")
                            .foregroundStyle(.secondary)
                    case .dock:
                        dockStep
                    case .appearance:
                        AppearanceSettings(setup: true)
                    case .files:
                        Text("Use the popup for quick access to recent files. Expand it into Files for tabs, split panes and a terminal, or choose Finder.")
                        FileHandlingSettings(catalog: catalog)
                        Divider()
                        Text("You can change these choices later in Taskbar Settings → Behavior → Files.")
                            .foregroundStyle(.secondary)
                    case .login:
                        loginStep
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .id(step)
            Divider().padding(.vertical, 16)
            HStack {
                if flow == .full && !last {
                    Button("Skip Setup") {
                        history.acknowledge(flow.steps)
                        if installed { login.configureOnce(enable: false) }
                        close()
                    }
                    .buttonStyle(.link)
                }
                Spacer()
                if index > 0 {
                    Button("Back") { index -= 1 }
                }
                Button(last ? (flow == .full ? "Finish" : "Done") : "Continue", action: advance)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .disabled(dock.busy)
        }
        .padding(26)
        .frame(width: 720, height: flow == .updates([.files]) ? 408 : 556)
        .onChange(of: step, initial: true) { history.acknowledge([step]) }
        .onAppear { if flow == .full { login.refresh() } }
    }

    private var dockStep: some View {
        Group {
            Text("A visible Dock at the bottom pushes Taskbar up. Move the Dock to the left and hide it until you reach the left edge, or continue to keep your current settings.")
            HStack {
                Button("Move Dock Left and Auto-Hide") { Task { await dock.perform(.moveAndHide) } }
                    .disabled(dock.busy)
                Button(position == .top ? "Move Taskbar to Bottom" : "Move Taskbar to Top") {
                    position = position == .top ? .bottom : .top
                }
            }
            Divider()
            DockSettings(dock: dock)
            Text("Changes take effect immediately. Restore the original Dock in Taskbar Settings → Behavior.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var loginStep: some View {
        Group {
            Text("Start Taskbar when you sign in so your windows are ready to switch.")
            if !installed {
                Text("Move Taskbar to Applications and reopen it to set up automatic launch.")
            } else if login.needsSetup && (login.status == .notRegistered || login.status == .notFound) {
                Toggle("Launch Taskbar at login", isOn: $enableLogin).toggleStyle(.switch)
            } else {
                LoginItemSettings(login: login)
            }
            Divider()
            Label("Right-click the bar and choose Taskbar Settings to change these options or reopen setup under Behavior.", systemImage: "gearshape")
                .foregroundStyle(.secondary)
        }
    }

    private func advance() {
        if !last {
            index += 1
            if step == .login { login.refresh() }
            return
        }
        if flow == .full && login.needsSetup && installed {
            login.configureOnce(enable: enableLogin)
            if login.failure != nil || login.status == .requiresApproval { return }
        }
        close()
    }
}
