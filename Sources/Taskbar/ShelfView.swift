import AppKit
import SwiftUI

enum ShelfPopup {
    case drawer
    case calendar
    case sound

    var size: CGSize {
        switch self {
        case .drawer: CGSize(width: 336, height: 408)
        case .calendar: CGSize(width: 300, height: 300)
        case .sound: CGSize(width: 386, height: 424)
        }
    }
}

private struct ShelfHitHeight: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private extension EnvironmentValues {
    var shelfHitHeight: CGFloat? {
        get { self[ShelfHitHeight.self] }
        set { self[ShelfHitHeight.self] = newValue }
    }
}

struct ShelfView: View {
    static let height: CGFloat = 32
    static let resizeBorder: CGFloat = 4
    private static let controlHeight = height - resizeBorder
    private static let buttonHeight: CGFloat = 26

    private struct TaskDrag {
        let id: UInt64
        let offset: CGFloat
    }

    @GestureState private var drag: TaskDrag?
    @State private var hoveringDesktop = false

    @ObservedObject var store: WindowStore
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var extensions: ExtensionStore
    @ObservedObject var shortcuts: TaskbarShortcuts
    var options = BarOptions()
    @Environment(\.shelfPalette) private var palette
    let displayID: CGDirectDisplayID
    let openSettings: () -> Void
    private var isPrimary: Bool { displayID == store.primaryDisplayID }
    private var showsDesktopButton: Bool {
        if options.desktop.shows(onMain: isPrimary) { return true }
        // Keep undo reachable if the last visible button was hidden or disconnected.
        let hasOtherButton = store.hasOtherDisplays && options.desktop.shows(onMain: false)
        return isPrimary && !hasOtherButton && (store.isDesktopShown || store.changingDesktop)
    }

    let show: (ShelfPopup) -> Void
    let dismissPopup: () -> Void
    let hoverWindow: (ShelfWindow, Bool) -> Void
    let toggleWindow: (ShelfWindow) -> Void
    let toggleDesktop: () -> Void
    let launchShortcut: (ShelfApp) -> Void

    var body: some View {
        HStack(spacing: 8) {
            controls(extensions.leading)
            if catalog.isPresenting {
                Image(systemName: "play.display")
                    .foregroundStyle(palette.symbol)
                    .accessibilityLabel("Presentation Mode on")
                    .help("Presentation Mode is on. Right-click the bar to turn it off.")
            }
            windowArea
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.controlHeight)
            if isPrimary {
                if let error = store.actionError ?? catalog.launchError {
                    Button {
                        store.dismissActionError()
                        catalog.dismissLaunchError()
                    } label: {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.warning)
                            .lineLimit(1)
                            .frame(maxWidth: 200)
                            .padding(.horizontal, 6)
                            .frame(height: Self.buttonHeight)
                    }
                    .buttonStyle(ShelfButtonStyle())
                    .help("\(error) Click to dismiss.")
                    .accessibilityHint("Dismisses this warning")
                }
            }
            controls(extensions.trailing)
            if showsDesktopButton {
                let label = store.isDesktopShown
                    ? (catalog.isPresenting ? "Restore Presentation Windows" : "Restore Windows")
                    : "Show Desktop"
                DesktopButton(label: label, enabled: store.isTrusted) {
                    dismissPopup()
                    toggleDesktop()
                }
                .frame(width: 12, height: Self.controlHeight)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.foreground.opacity(store.changingDesktop ? 0.22 : hoveringDesktop ? 0.09 : 0))
                    Rectangle().fill(palette.foreground.opacity(0.2)).frame(width: 1, height: 22)
                }
                .onHover { hoveringDesktop = $0 }
            }
        }
        .environment(\.shelfHitHeight, Self.controlHeight)
        .padding(.leading, 8)
        .frame(height: Self.controlHeight)
        .contentShape(.rect)
        .contextMenu {
            ForEach(catalog.quickAccessApps) { app in
                Button {
                    dismissPopup()
                    launchShortcut(app)
                } label: {
                    Label { Text(app.name) } icon: { Image(nsImage: app.menuIcon) }
                }
            }
            if !catalog.quickAccessApps.isEmpty { Divider() }
            if options.launcher.shows(onMain: true) || (store.hasOtherDisplays && options.launcher.shows(onMain: false)) {
                Button("Applications…") { show(.drawer) }
            }
            presentationToggle
            Button("Taskbar Settings…", action: openSettings)
            Button("Restart Taskbar", action: AppRestart.restart)
        }
    }

    private var presentationToggle: some View {
        Toggle("Presentation Mode", isOn: $catalog.isPresenting)
    }

    @ViewBuilder private var windowArea: some View {
        if store.isTrusted {
            let windows = store.taskWindows.filter { $0.displayID == displayID }
            if windows.isEmpty && isPrimary {
                Text(catalog.needsPresentationApps ? "Presentation Mode · Choose apps in Settings → Applications" : "No open windows")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 7)
            } else {
                GeometryReader { geometry in
                    let width = TaskStripLayout.buttonWidth(available: geometry.size.width, count: windows.count)
                    ScrollView(.horizontal) {
                        HStack(spacing: TaskStripLayout.spacing) {
                            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                                windowButton(window, width: width, index: index, count: windows.count)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .scrollIndicators(.automatic)
                }
            }
        } else if isPrimary {
            Button("Window access unavailable", action: store.openAccessibilitySettings)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.symbol)
                .buttonStyle(ShelfButtonStyle())
                .help("Open Accessibility settings. If Taskbar is already enabled, remove the old entry and add this build.")
        } else {
            // Reserve the window area so trailing controls stay at the screen edge.
            Color.clear
        }
    }

    private func numberBadge(_ number: Int, for id: ShelfWindow.ID, compact: Bool) -> some View {
        let selected = shortcuts.selection == SlotInput.Selection(number: number, id: id)
        let size: CGFloat = compact ? 13 : 17
        return Text(String(number))
            .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(selected ? palette.background : palette.symbol)
            .padding(.horizontal, compact ? 2 : 4)
            .frame(minWidth: size, minHeight: size)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(palette.background)
                    .overlay { RoundedRectangle(cornerRadius: 4).fill(palette.symbol.opacity(selected ? 1 : 0.15)) }
            }
            .fixedSize()
    }

    private func windowButton(_ window: ShelfWindow, width: CGFloat, index: Int, count: Int) -> some View {
        let badged = store.applicationID(for: window).map(catalog.dockBadges.contains) ?? false
        let state = window.isMinimized ? "Minimized" : window.isFocused ? "Active" : "Open"
        let isDragging = drag?.id == window.id
        let slot = !shortcuts.unavailable && options.slotMode != .off ? store.slots.number(for: window.id) : nil
        let badge = options.slotMode.showsNumbers(commandHeld: shortcuts.numbersRevealed) ? slot : nil
        let compact = badge != nil && width < 58
        let showsTitle = width >= (badge == nil ? 58 : 86)
        return Button {
            dismissPopup()
            toggleWindow(window)
        } label: {
            HStack(spacing: 7) {
                HStack(spacing: 7) {
                    Image(nsImage: store.icon(for: window.pid))
                        .resizable()
                        .frame(width: 18, height: 18)
                        .opacity(window.isMinimized ? 0.62 : 1)
                        .overlay(alignment: .topTrailing) {
                            if badged { notificationDot }
                        }
                        .offset(x: compact ? -4 : 0, y: compact ? -2 : 0)
                    if showsTitle {
                        Text(window.title)
                            .opacity(window.isMinimized ? 0.62 : 1)
                            .font(.system(size: 12, weight: window.isFocused ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let badge, !compact {
                    numberBadge(badge, for: window.id, compact: false)
                }
            }
            .padding(.horizontal, showsTitle ? 9 : 0)
            .frame(width: width, height: Self.buttonHeight, alignment: showsTitle ? .leading : .center)
            .overlay(alignment: .bottomTrailing) {
                if let badge, compact {
                    numberBadge(badge, for: window.id, compact: true).padding(1)
                }
            }
        }
        .buttonStyle(ShelfButtonStyle(selected: window.isFocused))
        .accessibilityLabel("\(window.appName), \(window.title)")
        .accessibilityHint(slot.map { "Command + \($0)" } ?? "")
        .accessibilityValue(badged ? "\(state), Dock badge" : state)
        .onHover { hoverWindow(window, $0) }
        .onDisappear { hoverWindow(window, false) }
        .highPriorityGesture(reorderGesture(for: window, width: width))
        .offset(x: isDragging ? drag?.offset ?? 0 : 0)
        .zIndex(isDragging ? 1 : 0)
        .contextMenu {
            Button(window.isMinimized ? "Restore Window" : "Bring to Front") { store.raise(window) }
            Button("Close Window") { store.close(window) }
            Divider()
            Button("Quit \(window.appName)") { store.quit(window) }
            if let url = NSRunningApplication(processIdentifier: window.pid)?.bundleURL {
                let application = ShelfApp(url: url)
                AppModeMenu(catalog: catalog, app: application)
                if !catalog.pinnedIDs.contains(application.id) {
                    Button("Pin \(application.name) to Tray") { catalog.togglePin(application) }
                }
            }
            if count > 1 {
                Divider()
                Button("Move Left") { store.moveWindow(window.id, by: -1, on: displayID) }
                    .disabled(index == 0)
                Button("Move Right") { store.moveWindow(window.id, by: 1, on: displayID) }
                    .disabled(index == count - 1)
            }
            if options.thumbnails && !CGPreflightScreenCaptureAccess() {
                Divider()
                Button("Enable Window Previews…", action: WindowPreviews.openCaptureSettings)
            }
            Divider()
            presentationToggle
        }
    }

    private func reorderGesture(for window: ShelfWindow, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = TaskDrag(id: window.id, offset: value.translation.width)
            }
            .onChanged { _ in hoverWindow(window, false) }
            .onEnded { value in
                let offset = Int((value.translation.width / (width + TaskStripLayout.spacing)).rounded())
                store.moveWindow(window.id, by: offset, on: displayID)
            }
    }

    @ViewBuilder private func controls(_ ids: [String]) -> some View {
        let pins = catalog.pinnedApps.filter {
            options.pins.shows(onMain: isPrimary) || (isPrimary && catalog.modes[$0.id] == .icon)
        }
        let visible = ids.filter { id in
            switch id {
            case "launcher": return options.launcher.shows(onMain: isPrimary)
            case "pins": return !pins.isEmpty
            case "sound": return options.sound.shows(onMain: isPrimary)
            case "clock": return options.clock.shows(onMain: isPrimary)
            default:
                guard let plugin = extensions.plugins[id] else { return false }
                return plugin.enabled && (isPrimary || plugin.allDisplays) && (!catalog.isPresenting || plugin.present)
            }
        }
        if !visible.isEmpty {
            let left = ids == extensions.leading
            if !left { Divider().frame(height: 18) }
            let row = HStack(spacing: 3) {
                ForEach(visible, id: \.self) { id in control(id, pins: pins) }
            }
            ViewThatFits(in: .horizontal) {
                row.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { row }.scrollIndicators(.hidden)
                    .frame(width: CGDisplayBounds(displayID).width * 0.35)
            }
            .layoutPriority(1)
            if left { Divider().frame(height: 18) }
        }
    }

    @ViewBuilder private func control(_ id: String, pins: [ShelfApp]) -> some View {
        switch id {
        case "launcher":
            Button { show(.drawer) } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.symbol)
                    .frame(width: 36, height: Self.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel("Applications")
            .help("Applications")
        case "pins":
            if pins.count > 5 {
                ScrollView(.horizontal) { pinButtons(pins) }
                    .frame(width: 162)
                    .scrollIndicators(.automatic)
            } else if !pins.isEmpty {
                pinButtons(pins)
            }
        case "sound":
            Button { show(.sound) } label: {
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 14))
                    .frame(width: 32, height: Self.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel("Sound Output")
            .help("Sound Output")
        case "clock":
            Button { show(.calendar) } label: {
                TimelineView(.everyMinute) { context in
                    VStack(spacing: 0) {
                        Text(context.date, format: .dateTime.hour().minute()).font(.system(size: 11, weight: .semibold))
                        Text(context.date, format: .dateTime.month(.abbreviated).day()).font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                }
                .padding(.horizontal, 7)
                .frame(minWidth: 57, minHeight: Self.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel("Calendar")
            .help("Calendar")
        default:
            if let plugin = extensions.plugins[id] {
                ExtensionButton(plugin: plugin, store: extensions)
            }
        }
    }

    private var notificationDot: some View {
        Circle().fill(.red)
            .frame(width: 7, height: 7)
            .padding(1).background(palette.background, in: Circle())
            .offset(x: 2, y: -2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func pinButtons(_ pins: [ShelfApp]) -> some View {
        HStack(spacing: 3) {
            ForEach(pins) { app in
                let badged = catalog.dockBadges.contains(app.id)
                Button {
                    dismissPopup()
                    launchShortcut(app)
                } label: {
                    Image(nsImage: app.icon)
                        .resizable()
                        .frame(width: 19, height: 19)
                        .overlay(alignment: .topTrailing) {
                            if badged { notificationDot }
                        }
                        .frame(width: 30, height: Self.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Open \(app.name)")
                .accessibilityValue(badged ? "Dock badge" : "")
                .help(app.name)
                .contextMenu {
                    AppModeMenu(catalog: catalog, app: app)
                    if catalog.modes[app.id] != .icon {
                        Button("Unpin from Tray") { catalog.togglePin(app) }
                    }
                    Divider()
                    presentationToggle
                }
            }
        }
    }

}

// Give the screen edge its own mouse tracking, independent of the window drag gestures.
private struct DesktopButton: NSViewRepresentable {
    let label: String
    let enabled: Bool
    let action: () -> Void

    final class Control: NSButton {
        var toggle: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // Moving focus between apps during minimization can interrupt a
        // button's tracking loop. Handle each press once, before mouse-up.
        override func mouseDown(with event: NSEvent) {
            if isEnabled { activateDesktop() }
        }
        @objc func activateDesktop() { toggle?() }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control(frame: .zero)
        button.title = ""
        button.isBordered = false
        button.target = button
        button.action = #selector(Control.activateDesktop)
        button.setAccessibilityIdentifier("ShowDesktop")
        return button
    }

    func updateNSView(_ button: Control, context: Context) {
        button.isEnabled = enabled
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.toggle = action
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct ShelfButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected)
    }

    private struct Surface: View {
        let configuration: Configuration
        let selected: Bool
        @Environment(\.shelfHitHeight) private var hitHeight
        @State private var hovered = false
        @Environment(\.shelfPalette) private var palette

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? palette.highlight.opacity(configuration.isPressed ? 0.30 : 0.20)
                                       : palette.foreground.opacity(configuration.isPressed ? 0.17 : hovered ? 0.09 : 0))
                }
                // Expand the click target without stretching the visible highlight.
                .frame(height: hitHeight)
                .contentShape(.rect)
                .onHover { hovered = $0 }
        }
    }
}
