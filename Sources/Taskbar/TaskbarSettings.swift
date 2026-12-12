import AppKit
import SwiftUI

enum TaskbarTheme: String, CaseIterable {
    case slate = "Slate"
    case graphite = "Graphite"
    case midnight = "Midnight"
    case forest = "Forest"

    var background: Color {
        switch self {
        case .slate: Color(red: 0.08, green: 0.115, blue: 0.14)
        case .graphite: Color(white: 0.115)
        case .midnight: Color(red: 0.085, green: 0.085, blue: 0.20)
        case .forest: Color(red: 0.045, green: 0.145, blue: 0.115)
        }
    }

    var accent: Color {
        switch self {
        case .slate: Color(red: 0.47, green: 0.86, blue: 0.79)
        case .graphite: Color(white: 0.91)
        case .midnight: Color(red: 0.70, green: 0.69, blue: 1)
        case .forest: Color(red: 0.65, green: 0.92, blue: 0.57)
        }
    }
}

struct BarOptions: DynamicProperty {
    static var previewsEnabled: Bool { UserDefaults.standard.object(forKey: "windowThumbnails") as? Bool ?? true }
    static var fitEnabled: Bool { UserDefaults.standard.object(forKey: "fitWindows") as? Bool ?? true }

    @AppStorage("taskbarTheme") var theme = TaskbarTheme.slate
    @AppStorage("showLauncher") var launcher = true
    @AppStorage("showPins") var pins = true
    @AppStorage(UsageOptions.codexKey) var codex = false
    @AppStorage(UsageOptions.claudeKey) var claude = false
    @AppStorage("showSound") var sound = true
    @AppStorage("showClock") var clock = true
    @AppStorage("showDesktopButton") var desktop = true
    @AppStorage("commandLauncher") var commandLauncher = true
    @AppStorage(SlotMode.key) var slotMode = SlotMode.off
    @AppStorage("windowThumbnails") var thumbnails = true
    @AppStorage("fitWindows") var fit = true
}

struct TaskbarSettings: View {
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var store: WindowStore
    @ObservedObject var shortcuts: TaskbarShortcuts
    var options = BarOptions()
    @State private var section = 0
    @State private var search = ""
    @State private var customizedOnly = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $section) {
                Text("Appearance").tag(0)
                Text("Applications").tag(1)
                Text("Behavior").tag(2)
                Text("Access").tag(3)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 440)
            .padding(.vertical, 16)
            switch section {
            case 1: applications
            case 2: behavior
            case 3: access
            default: appearance
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(width: 596, height: 548, alignment: .top)
        .onExitCommand { NSApp.keyWindow?.close() }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Color theme").font(.headline)
            HStack(spacing: 12) {
                ForEach(TaskbarTheme.allCases, id: \.self) { theme in
                    Button { options.theme = theme } label: {
                        VStack(spacing: 7) {
                            HStack(spacing: 8) {
                                Image(systemName: "square.grid.2x2.fill")
                                Capsule().fill(theme.accent.opacity(0.35)).frame(height: 15)
                                if options.theme == theme { Image(systemName: "checkmark.circle.fill") }
                            }
                            .padding(12)
                            .foregroundStyle(theme.accent)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(theme.background, in: RoundedRectangle(cornerRadius: 9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(options.theme == theme ? Color.accentColor : .clear, lineWidth: 2)
                            }
                            Text(theme.rawValue).font(.callout)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.rawValue)
                    .accessibilityAddTraits(options.theme == theme ? .isSelected : [])
                }
            }

            Divider()
            Text("Main display").font(.headline)
            shortcut("Applications button", symbol: "square.grid.2x2", isOn: options.$launcher)
            shortcut("Pinned shortcuts", symbol: "pin", isOn: options.$pins)
            shortcut("Sound output", symbol: "speaker.wave.2", isOn: options.$sound)
            shortcut("Clock and calendar", symbol: "clock", isOn: options.$clock)
            shortcut("Show Desktop button", symbol: "macwindow", isOn: options.$desktop)
            Spacer(minLength: 0)
            Label("Other displays show only their windows. Choose the main display under Displays in System Settings.", systemImage: "display.2")
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortcut(_ name: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(name)
            Spacer()
            Toggle(name, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Window access").font(.headline)
            Text("Accessibility lets Taskbar read window titles, switch and resize windows, check Dock badges and handle Command shortcuts.")
            if store.isTrusted {
                Label("Accessibility enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Open Accessibility Settings…", action: store.openAccessibilitySettings)
            }
            Divider()
            Text("Window thumbnails").font(.headline)
            Text("Screen Recording lets Taskbar capture individual windows for previews. It saves no audio or video files. Quit and reopen Taskbar after changing this permission.")
            if CGPreflightScreenCaptureAccess() {
                Label("Screen Recording enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Open Screen Recording Settings…", action: WindowPreviews.openCaptureSettings)
            }
            Divider()
            Text("Spotify").font(.headline)
            Text("macOS may ask for Automation access the first time you use a Spotify playback button.")
            Spacer(minLength: 0)
            Text("Review or revoke access in System Settings under Privacy & Security.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var behavior: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keyboard shortcuts").font(.headline)
            option("Open Applications with Command", isOn: options.$commandLauncher,
                   detail: "Tap either Command key on its own to search for apps.")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Window numbers")
                    Spacer()
                    Picker("Window numbers", selection: options.$slotMode) {
                        ForEach(SlotMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 300)
                }
                if options.slotMode != .off && (!store.isTrusted || shortcuts.unavailable) {
                    Text(store.isTrusted ? "Window shortcuts unavailable. Turn them off and on to retry." :
                        "Enable Accessibility in Access to use window numbers.")
                        .font(.callout).foregroundStyle(.orange)
                } else {
                    Text("Hold ⌘, type a window number and release ⌘ to switch. Assigned numbers override app shortcuts such as browser tab selection.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Text("Window controls").font(.headline)
            option("Fit maximized windows above the bar", isOn: options.$fit,
                   detail: "Adjusts the focused window when its app allows resizing.")
            option("Show window thumbnails", isOn: options.$thumbnails,
                   detail: "Requires Screen Recording. Keeps previews in memory for minimized windows. Turning this off clears them.")
            Divider()
            Text("Usage indicators").font(.headline)
            option("Codex usage", isOn: options.$codex,
                   detail: "Runs the installed Codex CLI every two minutes. The CLI may contact OpenAI using your signed-in account.")
            option("Claude usage", isOn: options.$claude,
                   detail: "Reads local Claude usage history and optional Claude Code status line data. Hover over the percentage to see the time window.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func option(_ title: String, isOn: Binding<Bool>, detail: String) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private var applications: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let customized = catalog.customizedIDs
        let apps = catalog.apps.filter { app in
            (query.isEmpty || app.name.localizedStandardContains(query)) &&
                (!customizedOnly || customized.contains(app.id))
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                TextField("Search applications", text: $search)
                    .textFieldStyle(.roundedBorder)
                Toggle("Customized only", isOn: $customizedOnly)
            }
            Text("Always as icon keeps one shortcut on the right. Excluded apps stay in this list so you can restore them.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(apps) { app in
                let mode = catalog.modes[app.id] ?? .windows
                HStack(spacing: 10) {
                    Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                    Text(app.name).lineLimit(1)
                    Spacer()
                    Button { catalog.togglePin(app) } label: {
                        Image(systemName: catalog.pinnedIDs.contains(app.id) ? "pin.fill" : "pin")
                            .frame(width: 22, height: 24)
                    }
                    .disabled(mode != .windows)
                    .help(catalog.pinnedIDs.contains(app.id) ? "Unpin from the tray" : "Pin to the tray")
                    .accessibilityLabel("Tray pin for \(app.name)")
                    Button { catalog.toggleQuickAccess(app) } label: {
                        Image(systemName: catalog.quickAccessIDs.contains(app.id) ? "star.fill" : "star")
                            .frame(width: 22, height: 24)
                    }
                    .disabled(mode == .excluded)
                    .help(catalog.quickAccessIDs.contains(app.id) ? "Remove from Quick Access" : "Add to Quick Access")
                    .accessibilityLabel("Quick Access for \(app.name)")
                    Picker("Display \(app.name)", selection: Binding(
                        get: { catalog.modes[app.id] ?? .windows },
                        set: { catalog.setMode($0, for: app) }
                    )) {
                        ForEach(AppDisplayMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 3)
            }
            .listStyle(.bordered)
            .overlay {
                if apps.isEmpty {
                    if catalog.isLoading { ProgressView() } else { Text("No matching applications").foregroundStyle(.secondary) }
                }
            }
        }
    }
}

struct AppModeMenu: View {
    @ObservedObject var catalog: AppCatalog
    let app: ShelfApp

    var body: some View {
        Menu("Taskbar display") {
            ForEach(AppDisplayMode.allCases, id: \.self) { mode in
                Button { catalog.setMode(mode, for: app) } label: {
                    if (catalog.modes[app.id] ?? .windows) == mode {
                        Label(mode.rawValue, systemImage: "checkmark")
                    } else { Text(mode.rawValue) }
                }
            }
        }
    }
}
