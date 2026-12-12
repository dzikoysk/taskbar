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
        case .sound: CGSize(width: 286, height: 166)
        }
    }
}

struct BarBackdrop: View {
    @AppStorage("taskbarTheme") private var theme = TaskbarTheme.slate
    var body: some View { theme.background }
}

struct ShelfBackground: View {
    @AppStorage("taskbarTheme") private var theme = TaskbarTheme.slate
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(theme.background.opacity(0.97))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(0.14))
            }
    }
}

struct ShelfView: View {
    static let height: CGFloat = 32
    static let resizeBorder: CGFloat = 4
    private static let buttonHeight: CGFloat = 26

    private struct TaskDrag {
        let id: UInt64
        let offset: CGFloat
    }

    @GestureState private var drag: TaskDrag?

    @ObservedObject var store: WindowStore
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var usage: UsageIndicators
    @ObservedObject var shortcuts: TaskbarShortcuts
    var options = BarOptions()
    let displayID: CGDirectDisplayID
    let openSettings: () -> Void
    private var isPrimary: Bool { displayID == store.primaryDisplayID }
    let show: (ShelfPopup) -> Void
    let dismissPopup: () -> Void
    let hoverWindow: (ShelfWindow, Bool) -> Void
    let toggleWindow: (ShelfWindow) -> Void
    let toggleDesktop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if isPrimary && options.launcher {
                Button { show(.drawer) } label: {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(options.theme.accent)
                        .frame(width: 36, height: Self.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Applications")
                .help("Applications")

                Divider().frame(height: 18)
            }
            windowArea
                .frame(maxWidth: .infinity, alignment: .leading)
            if isPrimary {
                tray
            }
            if isPrimary && (options.desktop || store.isDesktopShown || store.changingDesktop) {
                Button {
                    dismissPopup()
                    toggleDesktop()
                } label: {
                    Rectangle().fill(.white.opacity(0.2))
                        .frame(width: 1, height: 22)
                        .frame(width: 12, height: Self.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle(selected: store.isDesktopShown))
                .accessibilityLabel(store.isDesktopShown ? "Restore Windows" : "Show Desktop")
                .help(store.isDesktopShown ? "Restore Windows" : "Show Desktop")
                .disabled(!store.isTrusted || store.changingDesktop)
            }
        }
        .padding(.leading, 8)
        .frame(height: Self.buttonHeight)
        .frame(height: Self.height - Self.resizeBorder, alignment: .top)
        .foregroundStyle(.white)
        .background(options.theme.background)
        .contextMenu {
            if isPrimary {
                ForEach(catalog.quickAccessApps) { app in
                    Button {
                        dismissPopup()
                        catalog.launch(app) {}
                    } label: {
                        Label { Text(app.name) } icon: { Image(nsImage: app.icon) }
                    }
                }
                if !catalog.quickAccessApps.isEmpty { Divider() }
                Button("Applications…") { show(.drawer) }
            }
            Button("Taskbar Settings…", action: openSettings)
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var windowArea: some View {
        if store.isTrusted {
            let windows = store.windows.filter { $0.displayID == displayID }
            if windows.isEmpty && isPrimary {
                Text("No open windows")
                    .font(.system(size: 12))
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
                .foregroundStyle(options.theme.accent)
                .buttonStyle(ShelfButtonStyle())
                .help("Open Accessibility settings. If Taskbar is already enabled, remove the old entry and add this build.")
        }
    }

    private func numberBadge(_ number: Int, for id: ShelfWindow.ID, compact: Bool) -> some View {
        let selected = shortcuts.selection == SlotInput.Selection(number: number, id: id)
        let size: CGFloat = compact ? 13 : 17
        return Text(String(number))
            .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(selected ? options.theme.background : options.theme.accent)
            .padding(.horizontal, compact ? 2 : 4)
            .frame(minWidth: size, minHeight: size)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(options.theme.background)
                    .overlay { RoundedRectangle(cornerRadius: 4).fill(options.theme.accent.opacity(selected ? 1 : 0.15)) }
            }
            .fixedSize()
    }

    private func windowButton(_ window: ShelfWindow, width: CGFloat, index: Int, count: Int) -> some View {
        let isDragging = drag?.id == window.id
        let slot = !shortcuts.unavailable && options.slotMode != .off ? store.slots.number(for: window.id) : nil
        let badge = options.slotMode.showsNumbers(commandHeld: shortcuts.commandHeld) ? slot : nil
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
                        .offset(x: compact ? -4 : 0, y: compact ? -2 : 0)
                    if showsTitle {
                        Text(window.title)
                            .font(.system(size: 12, weight: window.isFocused ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .opacity(window.isMinimized ? 0.62 : 1)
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
        .accessibilityValue(window.isMinimized ? "Minimized" : window.isFocused ? "Active" : "Open")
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

    private var tray: some View {
        let pins = catalog.pinnedApps.filter { options.pins || catalog.modes[$0.id] == .icon }
        return HStack(spacing: 3) {
            if !pins.isEmpty || options.codex || options.claude || options.sound || options.clock {
                Divider().frame(height: 18).padding(.trailing, 5)
            }
            if let error = store.actionError ?? catalog.launchError {
                Button {
                    store.dismissActionError()
                    catalog.dismissLaunchError()
                } label: {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                        .frame(maxWidth: 200)
                        .padding(.horizontal, 6)
                        .frame(height: Self.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle())
                .help("\(error) Click to dismiss.")
                .accessibilityHint("Dismisses this warning")
            }
            if pins.count > 5 {
                ScrollView(.horizontal) { pinButtons(pins) }
                    .frame(width: 162)
                    .scrollIndicators(.automatic)
            } else if !pins.isEmpty {
                pinButtons(pins)
            }
            if options.codex {
                usageIndicator("Codex", reading: usage.codex, fallback: "Codex CLI usage unavailable")
            }
            if options.claude {
                usageIndicator("Claude", reading: usage.claude, fallback: "Open Claude’s Usage settings or use Claude Code to update the reading.")
            }
            if options.sound {
                Button { show(.sound) } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 14))
                        .frame(width: 32, height: Self.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Sound Output")
                .help("Sound Output")
            }
            if options.clock {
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
            }
        }
    }

    private func pinButtons(_ pins: [ShelfApp]) -> some View {
        HStack(spacing: 3) {
            ForEach(pins) { app in
                let badged = catalog.dockBadges.contains(app.id)
                Button {
                    dismissPopup()
                    catalog.launch(app) {}
                } label: {
                    Image(nsImage: app.icon)
                        .resizable()
                        .frame(width: 19, height: 19)
                        .overlay(alignment: .topTrailing) {
                            if badged {
                                Circle().fill(.red)
                                    .frame(width: 7, height: 7)
                                    .padding(1).background(.black, in: Circle())
                                    .offset(x: 2, y: -2)
                            }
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
                }
            }
        }
    }

    private func usageIndicator(_ name: String, reading: UsageReading?, fallback: String) -> some View {
        HStack(spacing: 3) {
            UsageMark(claude: name == "Claude").frame(width: 14, height: 14)
            Text(reading?.formatted ?? "–").monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .frame(height: Self.buttonHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) usage")
        .accessibilityValue(reading?.detail ?? "Unavailable")
        .help(reading.map { "\(name) \($0.detail)" } ?? fallback)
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
        @State private var hovered = false
        @AppStorage("taskbarTheme") private var theme = TaskbarTheme.slate

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? theme.accent.opacity(configuration.isPressed ? 0.30 : 0.20)
                                       : .white.opacity(configuration.isPressed ? 0.17 : hovered ? 0.09 : 0))
                }
                .contentShape(.rect)
                .onHover { hovered = $0 }
        }
    }
}
