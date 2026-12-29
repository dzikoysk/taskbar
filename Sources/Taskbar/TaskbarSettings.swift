import AppKit
import SwiftUI

struct ControlPlacement: DynamicProperty {
    enum Location: String, CaseIterable {
        case main = "Main display"
        case other = "Other displays"
        case all = "All displays"
        case hidden = "Hidden"
    }

    @AppStorage private var main: Bool
    @AppStorage private var other: Bool

    init(_ key: String, store: UserDefaults? = nil) {
        // Keep the existing switch as the main display preference.
        _main = AppStorage(wrappedValue: true, key, store: store)
        _other = AppStorage(wrappedValue: false, key + "OnOtherDisplays", store: store)
    }

    func shows(onMain: Bool) -> Bool { onMain ? main : other }

    var location: Location {
        get { main ? (other ? .all : .main) : (other ? .other : .hidden) }
        nonmutating set {
            main = newValue == .main || newValue == .all
            other = newValue == .other || newValue == .all
        }
    }

    func picker(_ name: String) -> some View {
        Picker(name, selection: Binding(get: { location }, set: { location = $0 })) {
            ForEach(Location.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .frame(width: 144)
    }
}

struct FileHandlingSettings: View {
    @ObservedObject private var reveal = RevealInFiles.shared
    @ObservedObject var catalog: AppCatalog
    @AppStorage(FileRouting.buttonKey) var filesButton = FileRouting.Button.popup
    @AppStorage(FileRouting.expandKey) var expandInFiles = true
    @AppStorage(FileRouting.extensionsKey) var extensionFoldersInFiles = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Files").font(.headline)
                Spacer()
                Toggle("Enable standalone Files", isOn: Binding(
                    get: { catalog.filesEnabled },
                    set: { enabled in
                        #if !TASKBAR_SETUP_PREVIEW
                        guard enabled || reveal.setEnabled(false) else { return }
                        #endif
                        catalog.filesEnabled = enabled
                    }
                ))
                .toggleStyle(.switch).controlSize(.small)
            }
            if catalog.filesEnabled {
                destination("Taskbar folder button", selection: $filesButton) {
                    ForEach(FileRouting.Button.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if filesButton == .popup {
                    destination("Expand popup in", selection: $expandInFiles) {
                        Text("Files").tag(true)
                        Text("Finder").tag(false)
                    }
                }
                destination("Open extension folders in", selection: $extensionFoldersInFiles) {
                    Text("Files").tag(true)
                    Text("Finder").tag(false)
                }
            } else {
                Text("The folder button and extension folders open in Finder. Existing Files windows stay open.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            #if !TASKBAR_SETUP_PREVIEW
            if catalog.filesEnabled || reveal.enabled {
                Divider()
                Toggle("Redirect “Reveal in Finder” to Files", isOn: Binding(
                    get: { reveal.enabled },
                    set: { _ = reveal.setEnabled($0) }
                ))
                .toggleStyle(.switch).controlSize(.small)
                Text(reveal.message ?? "Applies to supporting apps across macOS. Open, Save and upload dialogs stay unchanged. You may need to reopen apps.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            #endif
        }
        .onAppear { reveal.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reveal.refresh()
        }
    }

    private func destination<Value: Hashable>(_ title: String, selection: Binding<Value>,
                                               @ViewBuilder choices: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection, content: choices)
                .labelsHidden().pickerStyle(.segmented).frame(width: 238).controlSize(.small)
        }
    }
}

struct BarOptions: DynamicProperty {
    static var previewsEnabled: Bool { UserDefaults.standard.object(forKey: "windowThumbnails") as? Bool ?? true }
    static var fitEnabled: Bool { UserDefaults.standard.object(forKey: "fitWindows") as? Bool ?? true }

    @AppStorage(FileRouting.buttonKey) var filesButton = FileRouting.Button.popup
    var launcher = ControlPlacement("showLauncher")
    var pins = ControlPlacement("showPins")
    @AppStorage("monochromePins") var monochromePins = false
    var files = ControlPlacement("showFiles")
    var media = ControlPlacement("showMedia")
    @AppStorage("mediaShowTitle") var mediaShowTitle = true
    enum MediaIcon: String { case automatic, color, monochrome, hidden }
    @AppStorage("mediaIcon") var mediaIcon = MediaIcon.automatic
    @AppStorage("mediaTextOrder") var mediaTextOrder = PlayerStyle.TextOrder.initial(in: .standard)
    @AppStorage("mediaPosition") var mediaPosition = PlayerStyle.Position.left
    @AppStorage("mediaIconLast") var mediaIconLast = false
    @AppStorage("mediaFixedWidth") var mediaFixedWidth = true
    @AppStorage("mediaTitleWidth") var mediaTitleWidth = 128
    @AppStorage("mediaAttachIcon") var mediaAttachIcon = true
    @AppStorage("mediaShowPlayback") var mediaShowPlayback = true
    @AppStorage("spotifyAccentLikes") var accentLikes = false
    @AppStorage("mediaCover") var mediaCover = true
    @AppStorage("mediaReplaceWindow") var mediaReplaceWindow = false
    var canReplacePlayerWindow: Bool { mediaShowTitle || mediaIcon != .hidden }

    var playerStyle: PlayerStyle {
        PlayerStyle(showTitle: mediaShowTitle, text: mediaTextOrder, position: mediaPosition,
                    width: mediaFixedWidth ? CGFloat(max(60, min(400, mediaTitleWidth))) : nil,
                    iconLast: mediaIconLast, showIcon: mediaIcon != .hidden,
                    cover: mediaCover, attachIcon: mediaAttachIcon, showPlayback: mediaShowPlayback,
                    monochrome: mediaIcon == .monochrome, accentLikes: accentLikes)
    }
    var sound = ControlPlacement("showSound")
    var clock = ControlPlacement("showClock")
    @AppStorage(FullScreenMode.key) var fullScreen = FullScreenMode.autoHide
    @AppStorage(FullScreenMode.animationKey) var animateFullScreen = FullScreenMode.defaultAnimation
    @AppStorage(FullScreenMode.delayKey) var revealDelay = FullScreenMode.defaultDelay
    @AppStorage("showClockDate") var showClockDate = false
    var desktop = ControlPlacement("showDesktopButton")
    @AppStorage(LauncherShortcut.key) var launcherShortcut = LauncherShortcut.read(from: .standard)
    @AppStorage(ShortcutPreferences.delayKey) var numberDelay = ShortcutPreferences.defaultDelay
    @AppStorage(SharedWindowOrder.key) var showsAllDisplays = false

    var windowDisplayPicker: some View {
        Picker("Show window buttons from", selection: $showsAllDisplays) {
            Text("Current display").tag(false)
            Text("All displays").tag(true)
        }
        .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 144)
    }

    @AppStorage(SlotMode.key) var slotMode = SlotMode.off
    @AppStorage("windowThumbnails") var thumbnails = true
    @AppStorage(FastMinimize.key) var fastMinimize = false
    @AppStorage("fitWindows") var fit = true
}

@Observable final class SettingsNavigation {
    static let calendar = 7
    var section = 0
}

// SwiftUI's segmented picker can give every tab the width of the longest label
// in a titled window. Let AppKit fit each segment to its own label.
private struct SettingsTabs: NSViewRepresentable {
    let navigation: SettingsNavigation
    static let tabs = [("Appearance", 0), ("Layout", 5), ("Extensions", 6), ("Applications", 1),
                       ("Behavior", 2), ("Calendar", SettingsNavigation.calendar), ("Access", 3), ("Updates", 4)]

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: Self.tabs.map { $0.0 }, trackingMode: .selectOne,
                                         target: navigation, action: #selector(SettingsNavigation.selectTab))
        control.segmentDistribution = .fillProportionally
        control.setAccessibilityLabel("Settings")
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.selectedSegment = Self.tabs.firstIndex { $0.1 == navigation.section } ?? 0
    }
}

private extension SettingsNavigation {
    @MainActor @objc func selectTab(_ sender: NSSegmentedControl) {
        guard SettingsTabs.tabs.indices.contains(sender.selectedSegment) else { return }
        section = SettingsTabs.tabs[sender.selectedSegment].1
    }
}

struct TaskbarSettings: View {
    @Bindable var navigation: SettingsNavigation
    let agenda: CalendarAgenda
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var store: WindowStore
    @ObservedObject var shortcuts: TaskbarShortcuts
    let updates: AppUpdates
    let extensions: ExtensionStore
    var options = BarOptions()
    let dock: DockController
    let showSetup: () -> Void
    @State private var search = ""
    @State private var customizedOnly = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabs(navigation: navigation)
                .padding(.vertical, 16)
            switch navigation.section {
            case 1: applications.onAppear { catalog.reload() }
            case 2: behavior
            case SettingsNavigation.calendar: CalendarSettings(agenda: agenda)
            case 3: access
            case 4: UpdateSettings(updates: updates)
            case 5: LayoutSettings(store: extensions, catalog: catalog, manage: { navigation.section = 6 })
            case 6: ExtensionSettings(store: extensions)
            default: ScrollView { AppearanceSettings().padding(.horizontal, 4) }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(width: 720, height: 600, alignment: .top)
        .onExitCommand { NSApp.keyWindow?.close() }
    }

    private var access: some View {
        ScrollView { accessOptions.padding(.trailing, 6) }
    }

    private var accessOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            WindowAccessSettings(store: store, agenda: agenda)
            Divider()
            Text("Audio mixer").font(.headline)
            Text("Per-app volume may need system audio access. Taskbar never saves audio.")
            Divider()
            Text("Automation").font(.headline)
            Text("Taskbar asks before controlling the Dock via System Events or controlling a media app.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var behavior: some View {
        ScrollView {
            behaviorOptions.padding(.trailing, 6)
        }
    }

    private var behaviorOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Taskbar setup").font(.headline)
                Spacer()
                Button("Open Setup…", action: showSetup)
            }
            LoginItemSettings()
            Divider()
            DockSettings(dock: dock)
            Divider()
            FileHandlingSettings(catalog: catalog)
            Divider()
            HStack {
                Text("Full-screen apps").font(.headline)
                Spacer()
                Picker("Full-screen apps", selection: options.$fullScreen) {
                    ForEach(FullScreenMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if options.fullScreen == .visible {
                Text("Taskbar covers part of the full-screen app. Maximize the window instead to leave room for Taskbar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if options.fullScreen == .autoHide {
                HStack {
                    Text("Reveal delay")
                    Spacer()
                    Slider(value: options.$revealDelay, in: FullScreenMode.delayRange, step: 50)
                        .accessibilityLabel("Full-screen reveal delay")
                        .accessibilityValue("\(options.revealDelay, format: .number) milliseconds")
                        .frame(width: 230)
                    Text("\(options.revealDelay, format: .number) ms")
                        .monospacedDigit().frame(width: 66, alignment: .trailing)
                }
                Toggle("Fade Taskbar in and out", isOn: options.$animateFullScreen)
                Text("Hold the pointer at the edge where Taskbar normally appears.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("Keyboard shortcuts").font(.headline)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Open Applications")
                    Spacer()
                    Picker("Open Applications", selection: options.$launcherShortcut) {
                        ForEach(LauncherShortcut.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                Text("Double-tap the same key to search for apps.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Window numbers")
                    Spacer()
                    Picker("Window numbers", selection: options.$slotMode) {
                        ForEach(SlotMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if options.slotMode != .off && (!store.isTrusted || shortcuts.unavailable) {
                    Text(store.isTrusted ? "Window shortcuts unavailable. Turn them off and on to retry." :
                        "Enable Accessibility in Access to use window numbers.")
                        .font(.callout).foregroundStyle(.orange)
                } else {
                    Text("Hold ⌘ and press 1 then 2 to focus 1, then 12 if available or 2 otherwise. Release ⌘ to reset. Assigned shortcuts override browser tabs.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if options.slotMode == .command && options.launcherShortcut == .command {
                HStack(spacing: 10) {
                    Text("Show numbers after")
                    Spacer()
                    Slider(value: options.$numberDelay, in: ShortcutPreferences.delayRange, step: 10)
                        .accessibilityLabel("Show numbers after")
                        .accessibilityValue("\(options.numberDelay, format: .number) milliseconds")
                        .frame(width: 230)
                    Text("\(options.numberDelay, format: .number) ms")
                        .monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            }
            Divider()
            Text("Window controls").font(.headline)
            option("Keep maximized windows clear of Taskbar", isOn: options.$fit,
                   detail: "Adjusts the focused window when its app allows resizing.")
            option("Fast Minimize", isOn: options.$fastMinimize,
                   detail: "Skip the Dock animation for single-window apps when clicking a window button or Show Desktop.")
            option("Show window thumbnails", isOn: options.$thumbnails,
                   detail: "Requires Screen Recording. Keeps previews in memory for minimized windows. Turning this off clears them.")
            Button("Manage usage indicators in Extensions") { navigation.section = 6 }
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
            Text("Check Present for apps to show in Presentation Mode. Right-click the bar to switch modes. This filters Taskbar only. Other windows, the Dock and notifications can still appear.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(apps) { app in
                HStack(spacing: 10) {
                    Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                    Text(app.name).lineLimit(1).help(app.name)
                    Spacer()
                    AppPinButtons(catalog: catalog, app: app)
                    AppModePicker(catalog: catalog, app: app).frame(width: 168)
                    PresentationChoice(catalog: catalog, app: app)
                        .toggleStyle(.checkbox)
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

private struct PresentationChoice: View {
    @ObservedObject var catalog: AppCatalog
    let app: ShelfApp
    var title = "Present"

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { catalog.visibility.presentationIDs.contains(app.id) },
            set: { catalog.setPresented($0, for: app) }
        ))
        .disabled(catalog.modes[app.id] == .excluded)
        .accessibilityLabel("Show \(app.name) in Presentation Mode")
        .help("Show \(app.name) in Presentation Mode")
    }
}

private struct AppModePicker: View {
    @ObservedObject var catalog: AppCatalog
    let app: ShelfApp

    var body: some View {
        Picker("Display \(app.name)", selection: Binding(
            get: { catalog.modes[app.id] ?? .windows },
            set: { catalog.setMode($0, for: app) }
        )) {
            ForEach(AppDisplayMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
        }
        .labelsHidden()
    }
}

struct AppModeMenu: View {
    @ObservedObject var catalog: AppCatalog
    let app: ShelfApp

    var body: some View {
        Menu("Taskbar display") {
            AppModePicker(catalog: catalog, app: app).pickerStyle(.inline)
            Divider()
            PresentationChoice(catalog: catalog, app: app, title: "Show in Presentation Mode")
        }
    }
}

struct WindowAccessSettings: View {
    @ObservedObject var store: WindowStore
    var agenda: CalendarAgenda?
    @State private var recording = false

    var body: some View {
        WindowAccessControls(trusted: store.isTrusted, recording: recording,
                             openAccessibility: store.openAccessibilitySettings,
                             openRecording: WindowPreviews.openCaptureSettings)
        .onAppear { recording = CGPreflightScreenCaptureAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recording = CGPreflightScreenCaptureAccess()
        }
        if let agenda, !agenda.presenting {
            Divider()
            CalendarAccess(agenda: agenda)
        }
    }
}

struct WindowAccessControls: View {
    let trusted: Bool
    let recording: Bool
    let openAccessibility: () -> Void
    let openRecording: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Window access").font(.headline)
            Text("Accessibility lets Taskbar read window titles, switch and resize windows, check Dock badges and handle Command shortcuts.")
            if trusted {
                Label("Accessibility enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Open Accessibility Settings…", action: openAccessibility)
            }
            Divider()
            Text("Window thumbnails").font(.headline)
            Text("Screen Recording lets Taskbar capture individual windows for previews. It saves no audio or video files. Quit and reopen Taskbar after changing this permission.")
            if recording {
                Label("Screen Recording enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Open Screen Recording Settings…", action: openRecording)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AppearanceSettings: View {
    var setup = false
    var options = BarOptions()
    var colors = ShelfAppearance()
    @AppStorage(BarLayout.positionKey) private var position = BarLayout.Position.bottom
    @AppStorage(BarLayout.heightKey) private var height = BarLayout.heights.lowerBound
    @AppStorage(ShelfMetrics.roundedKey) private var roundedButtons = true
    @AppStorage(ShelfMetrics.marginKey) private var margin = ShelfMetrics.defaultMargin
    @AppStorage(TaskStripLayout.widthKey) private var buttonLimit = Int(TaskStripLayout.maximumWidth)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Color theme").font(.headline)
            HStack(spacing: 12) {
                ForEach(TaskbarTheme.allCases, id: \.self) { theme in
                    let palette = theme.palette(custom: colors.custom)
                    Button { colors.theme = theme } label: {
                        VStack(spacing: 7) {
                            HStack(spacing: 8) {
                                Image(systemName: colors.launcherIcon.rawValue)
                                Capsule().fill(palette.accent.opacity(0.55)).frame(height: 15)
                                if colors.theme == theme { Image(systemName: "checkmark.circle.fill") }
                            }
                            .padding(12)
                            .foregroundStyle(palette.symbol)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(palette.background, in: RoundedRectangle(cornerRadius: 9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(colors.theme == theme ? Color.accentColor : .clear, lineWidth: 2)
                            }
                            Text(theme.rawValue).font(.callout)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.rawValue)
                    .accessibilityAddTraits(colors.theme == theme ? .isSelected : [])
                }
            }

            HStack(spacing: 18) {
                ColorPicker("Background", selection: colors.color(\.backgroundRGB), supportsOpacity: false)
                    .fixedSize()
                ColorPicker("Accent", selection: colors.color(\.accentRGB), supportsOpacity: false)
                    .fixedSize()
                Spacer()
                Picker("Background style", selection: colors.$material) {
                    ForEach(BarMaterial.allCases, id: \.self) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if colors.reduceTransparency && colors.material != .solid {
                Text("Reduce Transparency is on in System Settings, so the bar stays solid.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if colors.material == .transparent {
                HStack(spacing: 14) {
                    Text("Opacity").frame(width: 116, alignment: .leading)
                    Slider(value: colors.$opacity, in: 0...1)
                        .accessibilityLabel("Background opacity")
                    Text(colors.opacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(width: 52, alignment: .trailing)
                }
            } else {
                Text("Changing a color saves it in Custom. Text adjusts to the background.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !setup {
                Divider()
                Text("Taskbar controls").font(.headline)
                HStack(spacing: 10) {
                    Image(systemName: "display.2").frame(width: 18).foregroundStyle(.secondary)
                    Text("Show window buttons from")
                    Spacer()
                    options.windowDisplayPicker
                }
                shortcut("Applications button", symbol: colors.launcherIcon.rawValue, placement: options.launcher)
                shortcut("Pinned shortcuts", symbol: "pin", placement: options.pins) {
                    Toggle("Transparent logos", isOn: options.$monochromePins)
                        .controlSize(.small)
                        .help("Use single-color logos. Right-click a tray icon to choose a custom PNG or SVG.")
                }
                shortcut("Files", symbol: "folder", placement: options.files)
                shortcut("Media player", symbol: "playpause", placement: options.media)
                shortcut("Audio mixer", symbol: "speaker.wave.2", placement: options.sound)
                shortcut("Clock and calendar", symbol: "clock", placement: options.clock)
                shortcut("Show Desktop", symbol: "macwindow", placement: options.desktop)
            }
            Divider()
            barStyle
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var barStyle: some View {
        let scaledWidth = Int((CGFloat(buttonLimit) * BarLayout(height: height).scale).rounded())
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Taskbar style").font(.headline)
                Spacer()
                Button("Reset") {
                    height = BarLayout.heights.lowerBound
                    position = .bottom
                    roundedButtons = true
                    margin = ShelfMetrics.defaultMargin
                    buttonLimit = Int(TaskStripLayout.maximumWidth)
                    colors.launcherIcon = .grid
                }
                .controlSize(.small)
                .disabled(height == BarLayout.heights.lowerBound && position == .bottom &&
                          roundedButtons && margin == ShelfMetrics.defaultMargin &&
                          buttonLimit == Int(TaskStripLayout.maximumWidth) && colors.launcherIcon == .grid)
                .help("Restore the default position, size, button style and app menu icon")
            }
            VStack(spacing: 8) {
                HStack(spacing: 14) {
                    Text("Position").frame(width: 116, alignment: .leading)
                    HStack {
                        Picker("Position", selection: $position) {
                            Text("Bottom").tag(BarLayout.Position.bottom)
                            Text("Top").tag(BarLayout.Position.top)
                        }
                        .labelsHidden()
                        .frame(width: 156)
                        Spacer()
                        Picker("App menu icon", selection: colors.$launcherIcon) {
                            ForEach(LauncherIcon.allCases, id: \.self) { icon in
                                Image(systemName: icon.rawValue).accessibilityLabel(icon.title)
                                    .help(icon.title).tag(icon)
                            }
                        }
                        .fixedSize()
                    }
                    .pickerStyle(.segmented)
                }
                HStack(spacing: 14) {
                    Text("Height").frame(width: 116, alignment: .leading)
                    Slider(value: Binding(get: { Double(height) }, set: { height = Int(($0 / 2).rounded()) * 2 }),
                           in: Double(BarLayout.heights.lowerBound)...Double(BarLayout.heights.upperBound))
                        .accessibilityLabel("Taskbar height")
                        .accessibilityValue("\(height) points")
                    Text("\(height) pt").frame(width: 52, alignment: .trailing)
                }
                HStack(spacing: 14) {
                    Text("Max button width").frame(width: 116, alignment: .leading)
                    Slider(value: Binding(get: { Double(buttonLimit) }, set: { buttonLimit = Int($0.rounded()) }),
                           in: Double(TaskStripLayout.widths.lowerBound)...Double(TaskStripLayout.widths.upperBound))
                        .accessibilityLabel("Maximum window button width")
                        .accessibilityValue("\(scaledWidth) points")
                        .help("Scales with the bar height. Buttons shrink to fit more windows.")
                    Text("\(scaledWidth) pt").frame(width: 52, alignment: .trailing)
                }
                HStack(spacing: 14) {
                    Text("Button margin").frame(width: 116, alignment: .leading)
                    Stepper("\(margin) px", value: $margin, in: ShelfMetrics.margins)
                        .fixedSize()
                        .accessibilityLabel("Button margin")
                        .accessibilityValue("\(margin) pixels")
                        .help("Sets the space above and below buttons, excluding the border.")
                    Spacer()
                    Toggle("Rounded corners", isOn: $roundedButtons)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help("Turn off with a 0 px margin for full-height rectangular buttons.")
                }
            }
            .monospacedDigit()
        }
    }

    private func shortcut(_ name: String, symbol: String, placement: ControlPlacement,
                          @ViewBuilder extra: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(name)
            Spacer()
            extra()
            placement.picker(name)
        }
    }
}
