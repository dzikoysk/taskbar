import AppKit
import SwiftUI

struct DrawerView: View {
    @ObservedObject var catalog: AppCatalog
    let launch: (ShelfApp) -> Void
    @State private var query = ""
    @State private var selectedID: ShelfApp.ID?
    @FocusState private var searchFocused: Bool

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var pinned: [ShelfApp] {
        let tray = catalog.pinnedApps
        let quick = catalog.quickAccessApps.filter { app in !tray.contains { $0.id == app.id } }
        return (tray + quick).filter(matchesSearch)
    }
    private var remaining: [ShelfApp] {
        let customized = catalog.customizedIDs
        return catalog.apps.filter { !customized.contains($0.id) && matchesSearch($0) }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    private func matchesSearch(_ app: ShelfApp) -> Bool {
        search.isEmpty || app.name.localizedStandardContains(search)
    }

    private func selectionIndex(in results: [ShelfApp]) -> Int? {
        results.firstIndex { $0.id == selectedID }
            ?? results.firstIndex { $0.name.localizedCaseInsensitiveCompare(search) == .orderedSame }
            ?? results.indices.first
    }

    var body: some View {
        let pins = pinned
        let others = remaining
        let results = pins + others
        let selected = selectionIndex(in: results).map { results[$0] }
        VStack(alignment: .leading, spacing: 10) {
            Text("Applications").font(.headline)
            TextField("Search applications", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onChange(of: query) { selectedID = nil }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                    guard key.modifiers.intersection([.command, .option, .shift, .control]).isEmpty,
                          let selection = selectionIndex(in: results) else { return .ignored }
                    let delta = key.key == .downArrow ? 1 : -1
                    let index = min(max(selection + delta, 0), results.count - 1)
                    selectedID = results[index].id
                    return .handled
                }
                .onSubmit {
                    let current = pinned + remaining
                    if let index = selectionIndex(in: current) {
                        launch(current[index])
                    }
                }
            if let error = catalog.launchError {
                Text(error).font(.caption).foregroundStyle(.yellow)
            }
            if results.isEmpty {
                if catalog.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading applications")
                } else {
                    Text("No matching applications").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(pins) { row($0, selected: $0.id == selected?.id).id($0.id) }
                            if !pins.isEmpty && !others.isEmpty { Divider().padding(.vertical, 4) }
                            ForEach(others) { row($0, selected: $0.id == selected?.id).id($0.id) }
                        }
                    }
                    .onChange(of: selected?.id) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: query) {
                        if let selected { proxy.scrollTo(selected.id) }
                    }
                }
            }
        }
        .onAppear { searchFocused = true }
    }

    private func row(_ app: ShelfApp, selected: Bool) -> some View {
        let iconOnly = catalog.modes[app.id] == .icon
        let trayPin = iconOnly || catalog.pinnedIDs.contains(app.id)
        let quickPin = catalog.quickAccessIDs.contains(app.id)
        return HStack(spacing: 5) {
            Button {
                launch(app)
            } label: {
                HStack(spacing: 9) {
                    Image(nsImage: app.icon).resizable().frame(width: 26, height: 26)
                    Text(app.name).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(height: 34)
            }
            .buttonStyle(ShelfButtonStyle(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
            pinButton(symbol: "pin", selected: trayPin, app: app, location: "Tray") { catalog.togglePin(app) }
                .disabled(iconOnly)
            pinButton(symbol: "star", selected: quickPin, app: app, location: "Quick Access") { catalog.toggleQuickAccess(app) }
        }
        .contextMenu { AppModeMenu(catalog: catalog, app: app) }
    }

    private func pinButton(symbol: String, selected: Bool, app: ShelfApp, location: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: selected ? "\(symbol).fill" : symbol)
                .foregroundStyle(selected ? .teal : .secondary)
                .frame(width: 25, height: 30)
        }
        .buttonStyle(ShelfButtonStyle())
        .accessibilityLabel(selected ? "Unpin \(app.name) from \(location)" : "Pin \(app.name) to \(location)")
        .help(selected ? "Unpin from \(location)" : "Pin to \(location)")
    }
}

struct CalendarPopup: View {
    @State private var day = Date()
    @State private var month = Date()
    @Environment(\.calendar) private var calendar
    let dismiss: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    private var gridStart: Date {
        let start = calendar.dateInterval(of: .month, for: month)?.start ?? month
        let offset = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: start) ?? start
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(month, format: .dateTime.month(.wide).year())
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                monthButton(-1, symbol: "chevron.backward", label: "Previous month")
                monthButton(1, symbol: "chevron.forward", label: "Next month")
            }
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(0..<7) { index in
                    let weekday = (calendar.firstWeekday - 1 + index) % 7
                    Text(calendar.shortStandaloneWeekdaySymbols[weekday])
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 18)
                        .accessibilityHidden(true)
                }
                ForEach(0..<42) { index in
                    if let date = calendar.date(byAdding: .day, value: index, to: gridStart) {
                        dayButton(date)
                    }
                }
            }
            Divider()
            HStack {
                Button("Today") {
                    day = Date()
                    month = day
                }
                Spacer()
                Button("Open Calendar") {
                    guard let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
                    NSWorkspace.shared.openApplication(at: calendar, configuration: .init())
                    dismiss()
                }
            }
        }
    }

    private func monthButton(_ offset: Int, symbol: String, label: String) -> some View {
        Button {
            let start = calendar.dateInterval(of: .month, for: month)?.start ?? month
            month = calendar.date(byAdding: .month, value: offset, to: start) ?? month
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
        }
        .buttonStyle(ShelfButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    private func dayButton(_ date: Date) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: date)
        let today = calendar.isDateInToday(date)
        let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
        return Button {
            day = date
            if !inMonth { month = date }
        } label: {
            Text(calendar.component(.day, from: date).formatted())
                .font(.system(size: 12, weight: selected || today ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(inMonth || selected ? .primary : .tertiary)
                .frame(maxWidth: .infinity, minHeight: 27)
                .overlay {
                    if today {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(.teal.opacity(0.7))
                    }
                }
        }
        .buttonStyle(ShelfButtonStyle(selected: selected))
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SoundPopup: View {
    @State private var output: SoundOutput?
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Sound Output").font(.headline)
            if let output {
                Text(output.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let volume = output.volume, output.canSetVolume {
                    Slider(
                        value: Binding(get: { self.output?.volume ?? volume }, set: {
                            self.output?.setVolume($0)
                            self.output = SoundOutput.current()
                        }),
                        in: 0...1
                    )
                    .accessibilityLabel("Output Volume")
                } else {
                    Text("Volume is controlled by this device.").font(.caption).foregroundStyle(.secondary)
                }
                if let muted = output.isMuted, output.canMute {
                    Button(muted ? "Unmute" : "Mute") {
                        output.setMuted(!muted)
                        self.output = SoundOutput.current()
                    }
                }
            } else {
                Text("No audio output is available.").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Sound Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
                dismiss()
            }
        }
        .onAppear { output = SoundOutput.current() }
        .onReceive(refresh) { _ in output = SoundOutput.current() }
    }
}
