import SwiftUI
import ServiceManagement

struct TaskbarSetup<Access: View>: View {
    private enum Step: Int, CaseIterable {
        case access, dock, appearance, login

        var title: String {
            switch self {
            case .access: "Window permissions"
            case .dock: "Make room for Taskbar"
            case .appearance: "Choose your look"
            case .login: "Launch at login"
            }
        }

        var symbol: String {
            switch self {
            case .access: "macwindow.on.rectangle"
            case .dock: "dock.rectangle"
            case .appearance: "paintpalette"
            case .login: "power"
            }
        }
    }

    let access: Access
    @ObservedObject var dock: DockController
    @ObservedObject var login = LoginItem.shared
    var installed = LoginItem.installed(at: Bundle.main.bundleURL)
    let close: () -> Void
    @State private var step = Step.access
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
                    Text("Step \(step.rawValue + 1) of \(Step.allCases.count)").foregroundStyle(.secondary)
                    Text(step.title).font(.title.bold())
                }
                Spacer()
                HStack(spacing: 5) {
                    ForEach(Step.allCases, id: \.self) { item in
                        Capsule().fill(item.rawValue <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.2))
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
                if step != .login {
                    Button("Skip Setup") {
                        if installed { login.configureOnce(enable: false) }
                        close()
                    }
                    .buttonStyle(.link)
                }
                Spacer()
                if let back = Step(rawValue: step.rawValue - 1) {
                    Button("Back") { step = back }
                }
                Button(step == .login ? "Finish" : "Continue", action: advance)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .disabled(dock.busy)
        }
        .padding(26)
        .frame(width: 720, height: 556)
        .onAppear { login.refresh() }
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
        if let next = Step(rawValue: step.rawValue + 1) {
            step = next
            login.refresh()
            return
        }
        if login.needsSetup && installed {
            login.configureOnce(enable: enableLogin)
            if login.failure != nil || login.status == .requiresApproval { return }
        }
        close()
    }
}
