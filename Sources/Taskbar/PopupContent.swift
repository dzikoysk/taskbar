import AppKit
import SwiftUI

struct DrawerView: View {
    @Environment(\.shelfPalette) private var palette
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
        catalog.unpinnedApps.filter(matchesSearch).sorted {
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
            Text(catalog.isPresenting ? "Presentation apps" : "Applications").font(.headline)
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
                Text(error).font(.caption).foregroundStyle(palette.warning)
            }
            if results.isEmpty {
                if catalog.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading applications")
                } else {
                    Text(catalog.needsPresentationApps && search.isEmpty ? "Choose apps in Settings → Applications." : "No matching applications")
                        .font(.subheadline).foregroundStyle(.secondary)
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
        HStack(spacing: 5) {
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
            AppPinButtons(catalog: catalog, app: app)
        }
        .contextMenu { AppModeMenu(catalog: catalog, app: app) }
    }

}

// Each button observes the catalog even if the app stays in the same section
// of the lazy list when its other shortcut changes.
struct AppPinButtons: View {
    @ObservedObject var catalog: AppCatalog
    let app: ShelfApp

    var body: some View {
        let mode = catalog.modes[app.id] ?? .windows
        let tray = mode == .icon || catalog.pinnedIDs.contains(app.id)
        let quick = catalog.quickAccessIDs.contains(app.id)
        HStack(spacing: 4) {
            button("pin", selected: tray, location: "Tray", locked: mode == .icon) {
                catalog.togglePin(app)
            }
            button("star", selected: quick, location: "Quick Access") {
                catalog.toggleQuickAccess(app)
            }
        }
        .disabled(mode == .excluded)
    }

    private func button(_ symbol: String, selected: Bool, location: String, locked: Bool = false,
                        action: @escaping () -> Void) -> some View {
        let label = locked ? "\(app.name) is always an icon" :
            (selected ? "Unpin \(app.name) from \(location)" : "Pin \(app.name) to \(location)")
        return ShelfPinButton(symbol: symbol, selected: selected, label: label, action: action)
            .disabled(locked)
    }
}

struct ShelfPinButton: View {
    let symbol: String
    let selected: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: selected ? "\(symbol).fill" : symbol)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background(.tint.opacity(selected ? 0.20 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}

struct CalendarPopup: View {
    @ObservedObject var catalog: AppCatalog
    @Environment(\.shelfPalette) private var palette
    let agenda: CalendarAgenda
    let settings: () -> Void
    @State private var events: [AgendaEvent]?
    @State private var agendaTime = Date()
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

    private struct Request: Equatable {
        let start: Date
        let revision: Int
    }

    private var showEvents: Bool { agenda.visible && !catalog.isPresenting }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(month, format: .dateTime.month(.wide).year())
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if showEvents {
                    Button {
                        Task { await agenda.requestSync() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .symbolEffect(.rotate, value: agenda.refreshingSources)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(ShelfButtonStyle())
                    .disabled(agenda.refreshingSources)
                    .accessibilityLabel("Refresh calendars")
                    .help("Ask macOS to sync calendars and reload events")
                }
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
            if showEvents {
                Divider()
                dailyAgenda
            }
            Divider()
            HStack {
                Button("Today") {
                    day = Date()
                    month = day
                }
                if !catalog.isPresenting {
                    Button(action: settings) {
                        if showEvents {
                            Image(systemName: "gearshape")
                        } else {
                            Text("Events…")
                        }
                    }
                    .accessibilityLabel("Calendar settings")
                    .help("Choose calendars and the meeting countdown")
                }
                Spacer()
                if catalog.visibility.includes("com.apple.iCal") {
                    Button("Open Calendar") {
                        guard let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
                        NSWorkspace.shared.openApplication(at: calendar, configuration: .init())
                        dismiss()
                    }
                }
            }
        }
        .tint(palette.foreground)
        .task(id: Request(start: gridStart, revision: agenda.revision)) {
            events = nil
            guard showEvents, let end = calendar.date(byAdding: .day, value: 42, to: gridStart) else { return }
            let result = await agenda.events(from: gridStart, to: end)
            if !Task.isCancelled && showEvents { events = result }
        }
    }

    private func events(on date: Date) -> [AgendaEvent] {
        guard showEvents, let interval = calendar.dateInterval(of: .day, for: date) else { return [] }
        return events?.filter { $0.occurs(during: interval) } ?? []
    }

    private var dailyAgenda: some View {
        let rows = events(on: day)
        let ends = Set(rows.compactMap { $0.meeting == nil ? nil : $0.end }).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            Text(day, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.headline)
            if events == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                Text(agenda.selected?.isEmpty == true ? "No calendars selected" : agenda.hiddenKinds.count == AgendaEvent.Kind.allCases.count ? "No event types selected" : "No events")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(rows.indices, id: \.self) { index in
                            let event = rows[index]
                            HStack(spacing: 9) {
                                Capsule().fill(event.color).frame(width: 3, height: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.title).lineLimit(1).help(event.title)
                                    Text(event.allDay ? "All day" : event.start.formatted(date: .omitted, time: .shortened)
                                         + " – " + event.end.formatted(date: .omitted, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if let link = event.joinLink(at: agendaTime) {
                                    Button("Join") {
                                        guard showEvents, event.joinLink(at: .now) != nil else { return }
                                        NSWorkspace.shared.open(link)
                                        dismiss()
                                    }
                                    .help(link.host ?? "Join meeting")
                                    .accessibilityLabel("Join \(event.title)")
                                }
                            }
                        }
                    }.padding(.trailing, 6)
                }.id(day)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: ends) {
            agendaTime = .now
            for end in ends where end > agendaTime {
                do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
                catch { return }
                agendaTime = .now
            }
        }
    }

    private func monthButton(_ offset: Int, symbol: String, label: String) -> some View {
        Button {
            let start = calendar.dateInterval(of: .month, for: month)?.start ?? month
            month = calendar.date(byAdding: .month, value: offset, to: start) ?? month
            day = calendar.isDate(month, equalTo: Date(), toGranularity: .month) ? Date() : month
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
        let entries = events(on: date)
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
                .overlay(alignment: .bottom) {
                    HStack(spacing: 2) {
                        ForEach(Array(entries.prefix(3).indices), id: \.self) { index in
                            Circle().fill(entries[index].color).frame(width: 4, height: 4)
                        }
                    }.padding(.bottom, 2)
                }
                .overlay {
                    if today {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(palette.symbol.opacity(0.7))
                    }
                }
        }
        .buttonStyle(ShelfButtonStyle(selected: selected))
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
        .accessibilityValue(entries.isEmpty ? "" : "\(entries.count) events")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
