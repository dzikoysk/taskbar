import EventKit
import SwiftUI

struct CalendarSettings: View {
    let agenda: CalendarAgenda
    var options = BarOptions()

    @ViewBuilder private var calendarSources: some View {
        let sources = Dictionary(grouping: agenda.calendars, by: \.sourceID).values.sorted {
            ($0.first?.source ?? "") < ($1.first?.source ?? "")
        }
        if sources.isEmpty {
            Text("No calendars found. Add an account in Calendar, then enable calendar sync.")
                .foregroundStyle(.secondary)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(sources, id: \.first?.sourceID) { calendars in
                        if let first = calendars.first {
                            let ids = calendars.map(\.id)
                            let all = agenda.selected?.isSuperset(of: ids) ?? true
                            HStack {
                                Text(first.source.isEmpty ? "Calendars" : first.source).font(.headline)
                                Spacer()
                                Button(all ? "Hide all" : "Show all") { agenda.select(ids, included: !all) }
                                    .buttonStyle(.link)
                            }
                            ForEach(calendars) { calendar in
                                Toggle(isOn: Binding(get: { agenda.selected?.contains(calendar.id) ?? true },
                                                     set: { agenda.select([calendar.id], included: $0) })) {
                                    HStack {
                                        Circle().fill(calendar.color).frame(width: 9, height: 9)
                                        Text(calendar.name).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }.padding(4)
            }
        }
    }

    private func setting(_ label: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private var eventOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Calendar events").font(.headline)
            setting("Show events in the calendar", Binding(
                get: { agenda.enabled }, set: { agenda.setEnabled($0) }))
                .disabled(agenda.requesting)
            if agenda.visible {
                ForEach(AgendaEvent.Kind.allCases, id: \.self) { kind in
                    setting(kind.label, Binding(
                        get: { !agenda.hiddenKinds.contains(kind) },
                        set: { agenda.setKind(kind, included: $0) }))
                }
                Text("Online meetings include Google Meet, Zoom and Teams links.")
                    .font(.callout).foregroundStyle(.secondary)
                Divider().padding(.vertical, 4)
                Text("Meeting alerts").font(.headline)
                setting("Show upcoming event badge", Binding(
                    get: { agenda.showUpcoming }, set: { agenda.setUpcoming($0) }))
                if agenda.showUpcoming {
                    HStack {
                        Text("Minutes before start")
                        Spacer()
                        let minutes = Binding(get: { agenda.leadMinutes }, set: { agenda.setLeadMinutes($0) })
                        TextField("Minutes", value: minutes, format: .number.grouping(.never))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 56)
                        Stepper("Minutes", value: minutes, in: CalendarAgenda.leadRange).labelsHidden()
                    }
                    .help("1–1440 minutes")
                }
                setting("Open popup at start", Binding(
                    get: { agenda.showAlerts }, set: { agenda.setAlerts($0) }))
                Text("Alerts apply to timed events. Presentation Mode hides events and alerts.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("macOS requires Full Access to read events. Taskbar never edits your calendars or sends events to a server.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if agenda.enabled { CalendarAccess(agenda: agenda) }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Clock").font(.headline)
                    setting("Show date below the time", options.$showClockDate)
                    Divider().padding(.vertical, 4)
                    if agenda.presenting {
                        Label("Calendar details are hidden in Presentation Mode.", systemImage: "eye.slash")
                    } else {
                        eventOptions
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if agenda.visible {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Calendar sources").font(.headline)
                        calendarSources
                    }
                    .frame(width: 300, alignment: .leading)
                }
            }
            if !agenda.presenting {
                Divider()
                Label("For Google Calendar, add Google in System Settings → Internet Accounts and turn on Calendars.",
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { if agenda.enabled { agenda.refresh() } }
    }
}

struct CalendarAccess: View {
    let agenda: CalendarAgenda

    private var status: String {
        switch agenda.access {
        case .notDetermined: "Not requested"
        case .denied: "Denied"
        case .restricted: "Restricted by macOS"
        case .writeOnly: "Write only"
        case .fullAccess: "Full Access granted"
        @unknown default: "Unavailable"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Calendars").font(.headline)
            Text("Optional. Taskbar needs Full Access to read events. Choose whether to show them in Settings → Calendar.")
                .fixedSize(horizontal: false, vertical: true)
            if agenda.access == .fullAccess {
                Label("Full Calendar Access granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    if agenda.requesting {
                        ProgressView().controlSize(.small)
                    } else if agenda.canRequestAccess {
                        if agenda.canPrompt {
                            Button("Allow Calendar Access…") { agenda.requestAccess() }
                        } else {
                            Text("Open Taskbar.app to request access.")
                        }
                    } else {
                        Button("Open Calendar Privacy Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { if !agenda.enabled { agenda.refresh() } }
    }
}
