import AppKit
import SwiftUI

enum ShelfPopup: Equatable {
    case drawer
    case calendar
    case meeting(AgendaEvent)
    case files
    case sound
    case plugin(String)

    var size: CGSize {
        switch self {
        case .drawer: CGSize(width: 336, height: 408)
        case .calendar: CGSize(width: 300, height: 300)
        case .meeting: CGSize(width: 350, height: 0)
        case .files: CGSize(width: 700, height: 448)
        case .plugin: CGSize(width: 330, height: 48)
        case .sound: CGSize(width: 386, height: 424)
        }
    }
}

private struct ShelfButtonMetrics: EnvironmentKey {
    static let defaultValue: ShelfMetrics? = nil
}

extension EnvironmentValues {
    var shelfButtonMetrics: ShelfMetrics? {
        get { self[ShelfButtonMetrics.self] }
        set { self[ShelfButtonMetrics.self] = newValue }
    }
}

struct ShelfView: View {
    @Environment(\.displayScale) private var displayScale

    private struct TaskDrag {
        let id: UInt64
        let offset: CGFloat
    }

    var edge = ShelfEdge()
    let agenda: CalendarAgenda
    let files: FilesModel
    @GestureState private var drag: TaskDrag?
    @State private var hoveringDesktop = false
    @State private var playerPanel = UUID()
    @State private var selectedPlayer: String?

    @ObservedObject var store: WindowStore
    @ObservedObject private var mediaPreferences = MediaPreferences.shared
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var extensions: ExtensionStore
    @ObservedObject var shortcuts: TaskbarShortcuts
    var options = BarOptions()
    @AppStorage(TaskStripLayout.widthKey) private var buttonLimit = Int(TaskStripLayout.maximumWidth)
    @AppStorage(ShelfMetrics.roundedKey) private var roundedButtons = true
    @AppStorage(ShelfMetrics.marginKey) private var margin = ShelfMetrics.defaultMargin
    @AppStorage(BarLayout.positionKey) private var position = BarLayout.Position.bottom
    @AppStorage(LauncherIcon.key) private var launcherIcon = LauncherIcon.grid
    @Environment(\.shelfPalette) private var palette
    let displayID: CGDirectDisplayID
    var spaceID: WindowSpaces.ID? = nil
    var fullScreenOverlay = false
    let openSettings: () -> Void
    private var isPrimary: Bool { displayID == store.primaryDisplayID }
    private var showsDesktopButton: Bool {
        if fullScreenOverlay { return false }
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
        GeometryReader { bounds in
            let metrics = ShelfMetrics(height: bounds.size.height, displayScale: displayScale,
                                       margin: margin, position: position, rounded: roundedButtons)
            // Keep the native Show Desktop control anchored to the last physical pixel.
            let reserved = showsDesktopButton ? metrics.points(12) + metrics.points(8) : 0
            row(width: max(0, bounds.size.width - reserved), metrics: metrics)
            if showsDesktopButton {
                let label = store.isDesktopShown
                    ? (catalog.isPresenting ? "Restore Presentation Windows" : "Restore Windows")
                    : "Show Desktop"
                DesktopButton(label: label, enabled: store.isTrusted) {
                    dismissPopup()
                    toggleDesktop()
                }
                .frame(width: metrics.points(12), height: bounds.size.height)
                .background {
                    if store.changingDesktop || hoveringDesktop {
                        ButtonHighlight(color: palette.foreground.opacity(store.changingDesktop ? 0.22 : 0.09), metrics: metrics)
                            .offset(y: metrics.centerOffset)
                    }
                    Rectangle().fill(palette.foreground.opacity(0.2))
                        .frame(width: 1, height: min(metrics.buttonHeight, metrics.points(22)))
                        .offset(y: metrics.centerOffset)
                }
                .onHover { hoveringDesktop = $0 }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .allowsHitTesting(spaceID == nil || !store.isTrusted || store.spaces.desktop(on: displayID) == spaceID)
        .coordinateSpace(name: "shelf")
        .onPreferenceChange(EdgePreference.self) { [edge] pieces in
            Task { @MainActor in edge.pieces = pieces }
        }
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

    private func row(width: CGFloat, metrics: ShelfMetrics) -> some View {
        let sessions = mediaSessions
        let current = sessions.first { $0.id == selectedPlayer } ?? sessions.first
        let active = spaceID == nil || store.spaces.desktop(on: displayID) == spaceID
        let replace = options.mediaReplaceWindow && options.canReplacePlayerWindow && active
            && current?.track.controls?.contains(.open) == true
        return HStack(spacing: metrics.points(8)) {
            controls(extensions.leading, sessions: sessions, metrics: metrics)
            if catalog.isPresenting {
                Image(systemName: "play.display")
                    .font(.system(size: metrics.points(13)))
                    .foregroundStyle(palette.symbol)
                    .offset(y: metrics.centerOffset)
                    .accessibilityLabel("Presentation Mode on")
                    .help("Presentation Mode is on. Right-click the bar to turn it off.")
            }
            // Keep the strip usable under pressure. A user's maximum label
            // width should never become a minimum on a small display.
            windowArea(metrics)
                .frame(minWidth: metrics.points(TaskStripLayout.minimumWidth), maxWidth: .infinity, alignment: .leading)
                .frame(height: metrics.height)
            if isPrimary {
                if let error = store.actionError ?? catalog.launchError {
                    Button {
                        store.dismissActionError()
                        catalog.dismissLaunchError()
                    } label: {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.system(size: metrics.points(11)))
                            .foregroundStyle(palette.warning)
                            .lineLimit(1)
                            .frame(maxWidth: metrics.points(200))
                            .padding(.horizontal, metrics.points(6))
                            .frame(height: metrics.buttonHeight)
                    }
                    .buttonStyle(ShelfButtonStyle())
                    .help("\(error) Click to dismiss.")
                    .accessibilityHint("Dismisses this warning")
                }
            }
            controls(extensions.trailing, sessions: sessions, metrics: metrics)
        }
        .onChange(of: replace ? current?.target?.bundleID : nil, initial: true) { _, bundle in
            store.setPlayer(bundle, panel: playerPanel)
        }
        .onDisappear { store.setPlayer(nil, panel: playerPanel) }
        .onChange(of: sessions) {
            if !sessions.contains(where: { $0.id == selectedPlayer }) { selectedPlayer = nil }
        }
        .environment(\.shelfButtonMetrics, metrics)
        .padding(.leading, metrics.points(8))
        .frame(width: width, height: metrics.height)
        .coordinateSpace(name: "taskbarRow")
    }

    private var presentationToggle: some View {
        Toggle("Presentation Mode", isOn: $catalog.isPresenting)
    }

    @ViewBuilder private func windowArea(_ metrics: ShelfMetrics) -> some View {
        if store.isTrusted {
            let (windows, slots) = store.panelContent(display: displayID, space: spaceID)
            if windows.isEmpty && isPrimary {
                Text(catalog.needsPresentationApps ? "Presentation Mode · Choose apps in Settings → Applications" : "No open windows")
                    .font(.system(size: metrics.points(12)))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .padding(.leading, metrics.points(7))
                    .offset(y: metrics.centerOffset)
            } else {
                GeometryReader { geometry in
                    let width = TaskStripLayout.buttonWidth(available: geometry.size.width, count: windows.count, limit: buttonLimit, metrics: metrics)
                    ScrollView(.horizontal) {
                        HStack(spacing: metrics.spacing) {
                            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                                windowButton(window, slots: slots, width: width, index: index, count: windows.count, metrics: metrics)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .scrollIndicators(.automatic)
                }
            }
        } else if isPrimary {
            Button("Window access unavailable", action: store.openAccessibilitySettings)
                .font(.system(size: metrics.points(12), weight: .medium))
                .foregroundStyle(palette.symbol)
                .buttonStyle(ShelfButtonStyle())
                .help("Open Accessibility settings. If Taskbar is already enabled, remove the old entry and add this build.")
        } else {
            // Reserve the window area so trailing controls stay at the screen edge.
            Color.clear
        }
    }

    private func numberBadge(_ number: Int, for id: ShelfWindow.ID, compact: Bool, metrics: ShelfMetrics) -> some View {
        let selected = shortcuts.selection == SlotInput.Selection(number: number, id: id)
        let size = metrics.points(compact ? 13 : 17)
        return Text(String(number))
            .font(.system(size: metrics.points(compact ? 10 : 11), weight: .semibold, design: .monospaced))
            .foregroundStyle(selected ? palette.background : palette.symbol)
            .padding(.horizontal, metrics.points(compact ? 2 : 4))
            .frame(minWidth: size, minHeight: size)
            .background {
                RoundedRectangle(cornerRadius: metrics.points(4))
                    .fill(palette.background)
                    .overlay { RoundedRectangle(cornerRadius: metrics.points(4)).fill(palette.symbol.opacity(selected ? 1 : 0.15)) }
            }
            .fixedSize()
    }

    private func windowButton(_ window: ShelfWindow, slots: WindowSlots, width: CGFloat, index: Int, count: Int, metrics: ShelfMetrics) -> some View {
        let badged = store.applicationID(for: window).map(catalog.dockBadges.contains) ?? false
        let state = window.isMinimized ? "Minimized" : window.isFocused ? "Active" : "Open"
        let status = window.isFullScreen ? "\(state), Full screen" : state
        let isDragging = drag?.id == window.id
        let slot = !shortcuts.unavailable && options.slotMode != .off ? slots.number(for: window.id) : nil
        let badge = options.slotMode.showsNumbers(commandHeld: shortcuts.numbersRevealed) ? slot : nil
        let compact = badge != nil && width < metrics.points(58)
        let titleWidth = metrics.points(badge == nil ? 58 : 86)
        let showsTitle = width >= titleWidth
        let inlineMarker = window.isFullScreen && width >= titleWidth + metrics.points(10) + metrics.points(7)
        let fullScreenIcon = Image(systemName: "arrow.up.left.and.arrow.down.right")
        return Button {
            dismissPopup()
            toggleWindow(window)
        } label: {
            HStack(spacing: metrics.points(7)) {
                HStack(spacing: metrics.points(7)) {
                    Image(nsImage: store.icon(for: window.pid))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: metrics.points(18), height: metrics.points(18))
                        .opacity(window.isMinimized ? 0.62 : 1)
                        .overlay(alignment: .topTrailing) {
                            if badged { notificationDot(metrics) }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if window.isFullScreen && !inlineMarker {
                                fullScreenIcon
                                    .font(.system(size: metrics.points(7), weight: .bold))
                                    .foregroundStyle(palette.symbol)
                                    .frame(width: metrics.points(11), height: metrics.points(11))
                                    .background(palette.background, in: Circle())
                                    .offset(x: -metrics.points(2), y: metrics.points(2))
                                    .accessibilityHidden(true)
                            }
                        }
                        .offset(x: compact ? -metrics.points(4) : 0, y: compact ? -metrics.points(2) : 0)
                    if inlineMarker {
                        fullScreenIcon.font(.system(size: metrics.points(10), weight: .medium))
                            .accessibilityHidden(true)
                    }
                    if showsTitle {
                        Text(window.title)
                            .opacity(window.isMinimized ? 0.62 : 1)
                            .font(.system(size: metrics.points(12), weight: window.isFocused ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let badge, !compact {
                    numberBadge(badge, for: window.id, compact: false, metrics: metrics)
                }
            }
            .padding(.horizontal, showsTitle ? metrics.points(9) : 0)
            .frame(width: width, height: metrics.buttonHeight, alignment: showsTitle ? .leading : .center)
            .overlay(alignment: .bottomTrailing) {
                if let badge, compact {
                    numberBadge(badge, for: window.id, compact: true, metrics: metrics).padding(metrics.points(1))
                }
            }
        }
        .buttonStyle(ShelfButtonStyle(selected: window.isFocused))
        .accessibilityLabel("\(window.appName), \(window.title)")
        .accessibilityHint(slot.map { "Command + \($0)" } ?? "")
        .accessibilityValue(badged ? "\(status), Dock badge" : status)
        .onHover { hoverWindow(window, $0) }
        .onDisappear { hoverWindow(window, false) }
        .highPriorityGesture(reorderGesture(for: window, width: width, metrics: metrics))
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

    private func reorderGesture(for window: ShelfWindow, width: CGFloat, metrics: ShelfMetrics) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("taskbarRow"))
            .updating($drag) { value, state, _ in
                state = TaskDrag(id: window.id, offset: value.translation.width)
            }
            .onChanged { _ in hoverWindow(window, false) }
            .onEnded { value in
                let offset = Int((value.translation.width / (width + metrics.spacing)).rounded())
                store.moveWindow(window.id, by: offset, on: displayID)
            }
    }

    private var mediaSessions: [MediaSession] {
        guard !catalog.isPresenting, options.media.shows(onMain: isPrimary) else { return [] }
        let sessions = extensions.installed.compactMap(\.mediaSession).filter { session in
            guard let target = session.target else { return true }
            return catalog.visibility.includes(target.bundleID)
                && !NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).isEmpty
        }
        return MediaSession.ranked(sessions, by: mediaPreferences, available: extensions.mediaSources)
    }

    @ViewBuilder private func controls(_ ids: [String], sessions: [MediaSession], metrics: ShelfMetrics) -> some View {
        let pins = catalog.pinnedApps.filter {
            options.pins.shows(onMain: isPrimary) || (isPrimary && catalog.modes[$0.id] == .icon)
        }
        let visible = ids.filter { id in
            switch id {
            case "launcher": return options.launcher.shows(onMain: isPrimary)
            case "pins": return !pins.isEmpty
            case "files": return !catalog.isPresenting && options.files.shows(onMain: isPrimary)
            case "media": return !sessions.isEmpty
            case "sound": return options.sound.shows(onMain: isPrimary)
            case "clock": return options.clock.shows(onMain: isPrimary)
            default:
                guard let plugin = extensions.plugins[id] else { return false }
                return plugin.hasBarControl && (isPrimary || plugin.allDisplays) && (!catalog.isPresenting || plugin.present)
            }
        }
        if !visible.isEmpty {
            let left = ids == extensions.leading
            if !left { Divider().frame(height: metrics.points(18)).offset(y: metrics.centerOffset) }
            let row = { (scrollPins: Bool) in
                HStack(spacing: metrics.points(3)) {
                    ForEach(visible, id: \.self) { id in
                        control(id, sessions: sessions, pins: pins, scrollPins: scrollPins, metrics: metrics)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                row(false).fixedSize(horizontal: true, vertical: false)
                if visible.contains("pins") { row(true) }
                ScrollView(.horizontal) { row(false) }.scrollIndicators(.hidden)
            }
            .layoutPriority(1)
            if left { Divider().frame(height: metrics.points(18)).offset(y: metrics.centerOffset) }
        }
    }

    @ViewBuilder private func control(_ id: String, sessions: [MediaSession], pins: [ShelfApp], scrollPins: Bool, metrics: ShelfMetrics) -> some View {
        let clockFont = Font.system(size: metrics.points(options.showClockDate ? 11 : 12), weight: .semibold)
        switch id {
        case "launcher":
            Button { show(.drawer) } label: {
                Image(systemName: launcherIcon.rawValue)
                    .font(.system(size: metrics.points(15), weight: .semibold))
                    .foregroundStyle(palette.symbol)
                    .frame(width: metrics.points(36), height: metrics.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel("Applications")
            .help("Applications")
        case "pins":
            // Leave room for window buttons and keep the clock and mixer outside the pin scroller.
            let iconWidth = metrics.points(30)
            let icons = pinButtons(pins, metrics: metrics, width: iconWidth)
            if scrollPins {
                ScrollView(.horizontal) { icons }
                    .frame(minWidth: iconWidth)
                    .scrollIndicators(.hidden)
            } else {
                icons
            }
        case "files":
            let action = catalog.filesEnabled ? options.filesButton : .finder
            Button {
                if action == .popup { show(.files) }
                else {
                    dismissPopup()
                    catalog.openFileBrowser(useFiles: action == .files)
                }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: metrics.points(14)))
                    .frame(width: metrics.points(32), height: metrics.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel(action == .finder ? "Finder" : "Files")
            .help(action == .popup ? "Files · Drop files here to pin them" : "Open Home in \(action.rawValue)")
            .dropDestination(for: URL.self) { urls, _ in
                guard action == .popup, !catalog.isPresenting else { return }
                files.pinDroppedFiles(urls)
            }
        case "media":
            MediaPlayerButton(sessions: sessions, metrics: metrics, style: options.playerStyle,
                              selectedID: $selectedPlayer, toggle: { app in
                dismissPopup()
                if let window = store.playerWindow(app.processIdentifier) {
                    toggleWindow(window)
                } else {
                    app.unhide()
                    app.activate()
                }
            }, logo: { running in
                guard let id = running.bundleIdentifier, let url = running.bundleURL else { return nil }
                let transparent = options.mediaIcon == .automatic
                    ? catalog.transparentPins[id] ?? options.monochromePins
                    : options.mediaIcon == .monochrome
                guard transparent else { return nil }
                let app = catalog.apps.first { $0.id == id } ?? ShelfApp(url: url)
                return TrayLogo(app: app, custom: catalog.trayLogos[id])
            }) { id, action in
                extensions.run(id, action: "ui:media:" + action)
            }
        case "sound":
            Button { show(.sound) } label: {
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: metrics.points(14)))
                    .frame(width: metrics.points(32), height: metrics.buttonHeight)
            }
            .buttonStyle(ShelfButtonStyle())
            .accessibilityLabel("Sound Output")
            .help("Sound Output")
        case "clock":
            TimelineView(.everyMinute) { context in
                let minutes = catalog.isPresenting ? nil : agenda.minutesUntilMeeting(at: context.date)
                HStack(spacing: 0) {
                    if let minutes, let event = agenda.nextMeeting {
                        let badgeHeight = min(metrics.buttonHeight, metrics.points(20))
                        let inset = max(0, (metrics.highlightHeight - badgeHeight) / 2)
                        Button { show(.meeting(event)) } label: {
                            HStack(spacing: metrics.points(4)) {
                                Image(systemName: event.meeting == nil ? "calendar" : "video.fill")
                                Text(event.title).lineLimit(1).frame(maxWidth: metrics.points(112))
                                Text("in \(minutes)m").foregroundStyle(palette.symbol)
                            }
                            .font(.system(size: metrics.points(10), weight: .semibold))
                            .padding(.horizontal, metrics.points(6))
                            .frame(height: badgeHeight)
                            .background(palette.symbol.opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: max(0, metrics.cornerRadius - inset)))
                            .padding(.leading, metrics.points(3))
                            .padding(.trailing, metrics.points(5))
                            .frame(height: metrics.buttonHeight)
                        }
                        .buttonStyle(ShelfButtonStyle())
                        .help("\(event.title) · \(event.start.formatted(date: .abbreviated, time: .shortened))")
                        .accessibilityLabel("\(event.title) in \(minutes) minutes")
                    }
                    Button { show(.calendar) } label: {
                        VStack(spacing: 0) {
                            Text(context.date, format: .dateTime.hour().minute())
                                .font(clockFont)
                            if options.showClockDate {
                                Text(context.date, format: .dateTime.month(.abbreviated).day())
                                    .font(.system(size: metrics.points(9))).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, metrics.points(5))
                        .frame(minWidth: metrics.points(44), minHeight: metrics.buttonHeight)
                    }
                    .buttonStyle(ShelfButtonStyle())
                    .accessibilityLabel("Calendar")
                }
                .monospacedDigit()
                .fixedSize()
            }
        default:
            if let plugin = extensions.plugins[id] {
                ExtensionButton(plugin: plugin, store: extensions, metrics: metrics) { show(.plugin(id)) }
            }
        }
    }

    private func notificationDot(_ metrics: ShelfMetrics) -> some View {
        Circle().fill(.red)
            .frame(width: metrics.points(7), height: metrics.points(7))
            .padding(metrics.points(1)).background(palette.background, in: Circle())
            .offset(x: metrics.points(2), y: -metrics.points(2))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func pinButtons(_ pins: [ShelfApp], metrics: ShelfMetrics, width: CGFloat) -> some View {
        HStack(spacing: metrics.points(3)) {
            ForEach(pins) { app in
                let badged = catalog.dockBadges.contains(app.id)
                let transparent = catalog.transparentPins[app.id] ?? options.monochromePins
                let iconSize = metrics.points(transparent ? 16 : 19)
                Button {
                    dismissPopup()
                    launchShortcut(app)
                } label: {
                    Group {
                        if transparent {
                            let custom = catalog.trayLogos[app.id]
                            // Slack's template fills the entire square, including the corners.
                            let size = metrics.points(app.id == "com.tinyspeck.slackmacgap" && custom == nil ? 12 : 14)
                            TrayLogo(app: app, custom: custom)
                                .frame(width: size, height: size)
                        } else {
                            Image(nsImage: app.icon).resizable().interpolation(.high)
                        }
                    }
                    .frame(width: iconSize, height: iconSize)
                    .overlay(alignment: .topTrailing) {
                        if badged { notificationDot(metrics) }
                    }
                    .offset(y: transparent ? 1 / metrics.displayScale : 0)
                    .frame(width: width, height: metrics.buttonHeight)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Open \(app.name)")
                .accessibilityValue(badged ? "Dock badge" : "")
                .help(app.name)
                .contextMenu {
                    AppModeMenu(catalog: catalog, app: app)
                    if transparent {
                        TrayLogoActions(app: app, catalog: catalog)
                    }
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
    var groupHovered = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected, groupHovered: groupHovered)
    }

    private struct Surface: View {
        let configuration: Configuration
        let selected: Bool
        let groupHovered: Bool
        @Environment(\.shelfButtonMetrics) private var metrics
        @State private var hovered = false
        @Environment(\.shelfPalette) private var palette

        var body: some View {
            configuration.label
                .background {
                    if selected || groupHovered || hovered || configuration.isPressed {
                        let color = selected ? palette.highlight.opacity(configuration.isPressed ? 0.30 : 0.20)
                                             : palette.foreground.opacity(configuration.isPressed ? 0.17 : 0.09)
                        ButtonHighlight(color: color, metrics: metrics)
                    }
                }
                // Expand the click target without stretching the visible highlight.
                .offset(y: metrics?.centerOffset ?? 0)
                .frame(height: metrics?.height)
                .contentShape(.rect)
                .onHover { hovered = $0 }
        }
    }
}

// The controls panel stops four points short of adjacent app windows so
// macOS can handle resizing. Paint the missing edge on the passive backdrop.
@MainActor
final class ShelfEdge: ObservableObject {
    struct Piece: Equatable {
        let frame: CGRect
        let clip: CGRect
        let radius: CGFloat
        let color: Color
    }

    @Published var pieces: [Piece] = []
}

private struct EdgePreference: PreferenceKey {
    static let defaultValue: [ShelfEdge.Piece] = []
    static func reduce(value: inout [ShelfEdge.Piece], nextValue: () -> [ShelfEdge.Piece]) {
        value += nextValue()
    }
}

private struct ButtonHighlight: View {
    let color: Color
    let metrics: ShelfMetrics?

    var body: some View {
        let radius = metrics?.cornerRadius ?? 8
        RoundedRectangle(cornerRadius: radius)
            .fill(color)
            .frame(height: metrics?.highlightHeight)
            .background {
                if let metrics, metrics.extendsIntoBorder {
                    GeometryReader { proxy in
                        let x = proxy.frame(in: .named("shelf")).minX
                        let width = proxy.size.width
                        let scroll = proxy.bounds(of: .scrollView(axis: .horizontal))
                        let frame = CGRect(x: x, y: metrics.highlightTop,
                                           width: width, height: metrics.highlightHeight)
                        let clip = CGRect(x: x + (scroll?.minX ?? 0),
                                          y: metrics.position == .bottom ? 0 : metrics.height,
                                          width: scroll?.width ?? width, height: BarLayout.border)
                        Color.clear.preference(key: EdgePreference.self, value: [
                            ShelfEdge.Piece(frame: frame, clip: clip, radius: radius, color: color)
                        ])
                    }
                }
            }
    }
}
