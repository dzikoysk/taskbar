import Combine
import EventKit
import SwiftUI

struct AgendaCalendar: Identifiable, Sendable {
    let id: String
    let name: String
    let source: String
    let sourceID: String
    let color: Color
}

struct AgendaEvent: Sendable, Equatable {
    struct Occurrence: Hashable {
        let id: String
        let start: Date
    }

    var itemID: String?
    var occurrence: Occurrence { Occurrence(id: itemID ?? calendarID + title, start: start) }
    var calendarID: String = ""
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
    let meeting: URL?

    enum Kind: String, CaseIterable {
        case online, timed, allDay

        var label: String {
            switch self {
            case .online: "Online meetings"
            case .timed: "Other timed events"
            case .allDay: "All-day events"
            }
        }
    }

    var kind: Kind { allDay ? .allDay : meeting == nil ? .timed : .online }

    func joinLink(at date: Date) -> URL? {
        date < end ? meeting : nil
    }

    func occurs(during day: DateInterval) -> Bool {
        if start == end { return start >= day.start && start < day.end }
        return start < day.end && end > day.start
    }

    static func meetingURL(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let path = url.path(percentEncoded: false).lowercased()
        guard !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        switch host {
        case "meet.google.com":
            guard path.range(of: "^/[a-z]{3}-[a-z]{4}-[a-z]{3}/?$", options: .regularExpression) != nil else { return nil }
        case "teams.microsoft.com", "teams.live.com":
            guard path.range(of: "^/(meet/[0-9]+|l/meetup-join/[^/]+(/[^/]+)?)/?$", options: .regularExpression) != nil
            else { return nil }
        default:
            guard host == "zoom.us" || host.hasSuffix(".zoom.us"),
                  path.range(of: "^/([jw]/[0-9]+|my/[a-z0-9._-]+)/?$", options: .regularExpression) != nil
            else { return nil }
        }
        return url
    }
}

protocol CalendarReading: Actor {
    nonisolated var access: EKAuthorizationStatus { get }
    func refreshSources()
    func calendars() -> [AgendaCalendar]
    func events(from start: Date, to end: Date, selected: Set<String>?) -> [AgendaEvent]
}

// EventKit's synchronous fetch and its mutable objects stay off the UI thread.
private actor CalendarReader: CalendarReading {
    nonisolated var access: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    private lazy var store = EKEventStore()
    private let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func color(_ calendar: EKCalendar) -> Color {
        calendar.cgColor.map { Color(cgColor: $0) } ?? .accentColor
    }

    private func describe(_ calendar: EKCalendar) -> AgendaCalendar {
        AgendaCalendar(id: calendar.calendarIdentifier, name: calendar.title, source: calendar.source?.title ?? "",
                       sourceID: calendar.source?.sourceIdentifier ?? "",
                       color: color(calendar))
    }

    func refreshSources() {
        guard access == .fullAccess else { return }
        store.refreshSourcesIfNecessary()
    }

    func calendars() -> [AgendaCalendar] {
        guard access == .fullAccess else { return [] }
        return store.calendars(for: .event).map(describe).sorted {
            ($0.source, $0.name) < ($1.source, $1.name)
        }
    }

    private func meeting(_ event: EKEvent) -> URL? {
        if let url = AgendaEvent.meetingURL(event.url) { return url }
        for text in [event.location, event.notes].compactMap({ $0 }) {
            let links = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
            for link in links {
                if let url = AgendaEvent.meetingURL(link.url) { return url }
            }
        }
        return nil
    }

    func events(from start: Date, to end: Date, selected: Set<String>?) -> [AgendaEvent] {
        guard !Task.isCancelled, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let calendars = store.calendars(for: .event).filter { selected?.contains($0.calendarIdentifier) ?? true }
        guard !calendars.isEmpty else { return [] }
        let query = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return store.events(matching: query).compactMap { event -> AgendaEvent? in
            guard !Task.isCancelled, event.status != .canceled, let calendar = event.calendar,
                  let start = event.startDate, let end = event.endDate,
                  event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true
            else { return nil }
            return AgendaEvent(itemID: event.calendarItemIdentifier, calendarID: calendar.calendarIdentifier,
                               title: event.title ?? "Untitled event", start: start, end: end,
                               allDay: event.isAllDay, color: color(calendar), meeting: meeting(event))
        }.sorted { $0.allDay != $1.allDay ? $0.allDay : $0.start < $1.start }
    }
}

@MainActor @Observable
final class CalendarAgenda {
    private let defaults: UserDefaults
    private let reader: any CalendarReading
    private(set) var enabled: Bool
    private(set) var selected: Set<String>?
    private(set) var hiddenKinds: Set<AgendaEvent.Kind>
    private(set) var showUpcoming: Bool
    private(set) var showAlerts: Bool
    private var checkedThrough: Date?
    struct Alert: Identifiable {
        let id = UUID()
        let event: AgendaEvent
    }
    private var alerts: [Alert] = []
    private var handledEarly: Set<AgendaEvent.Occurrence> = []
    var currentAlert: Alert? { visible && showAlerts ? alerts.first : nil }
    var onAlertChange: (() -> Void)?
    private(set) var requesting = false
    private(set) var revision = 0
    private(set) var refreshingSources = false
    private(set) var calendars: [AgendaCalendar] = []
    private(set) var nextMeeting: AgendaEvent?
    private(set) var leadMinutes: Int
    static let leadRange = 1...1440
    private(set) var access: EKAuthorizationStatus
    var presenting = false { didSet { if presenting != oldValue { refresh() } } }
    private var monitor: Task<Void, Never>?
    private var changes: AnyCancellable?

    init(defaults: UserDefaults = .standard, reader: any CalendarReading = CalendarReader()) {
        self.reader = reader
        access = reader.access
        self.defaults = defaults
        enabled = defaults.bool(forKey: "calendarEvents")
        hiddenKinds = Set((defaults.stringArray(forKey: "calendarHiddenKinds") ?? []).compactMap(AgendaEvent.Kind.init(rawValue:)))
        selected = defaults.stringArray(forKey: "calendarSelection").map(Set.init)
        showUpcoming = defaults.bool(forKey: "calendarEventBadge")
        // Preserve the existing badge opt-in once. Later badge changes never enable popups.
        if defaults.object(forKey: "calendarStartAlerts") == nil {
            defaults.set(defaults.bool(forKey: "calendarEventBadge"), forKey: "calendarStartAlerts")
        }
        showAlerts = defaults.bool(forKey: "calendarStartAlerts")
        let saved = defaults.integer(forKey: "calendarLeadMinutes")
        leadMinutes = Self.leadRange.contains(saved) ? saved : 15
    }

    var canPrompt: Bool { Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil }
    var canRequestAccess: Bool { access == .notDetermined || access == .writeOnly }
    var visible: Bool { enabled && !presenting && access == .fullAccess }

    func start() {
        let center = NotificationCenter.default
        changes = Publishers.MergeMany([
            center.publisher(for: .EKEventStoreChanged),
            center.publisher(for: NSApplication.didBecomeActiveNotification),
            center.publisher(for: .NSSystemTimeZoneDidChange),
            center.publisher(for: .NSSystemClockDidChange),
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        ]).debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in if let self, self.enabled || self.access != self.reader.access { self.refresh() } }
        if enabled { refresh() }
    }

    func stop() {
        changes = nil
        monitor?.cancel()
        monitor = nil
        checkedThrough = nil
        alerts.removeAll()
        onAlertChange?()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "calendarEvents")
        refresh()
        if value { requestAccess() }
    }

    func requestAccess() {
        guard !presenting, !requesting, canRequestAccess, canPrompt else { return }
        requesting = true
        Task {
            let store = EKEventStore()
            _ = try? await store.requestFullAccessToEvents()
            requesting = false
            refresh()
        }
    }

    func setKind(_ kind: AgendaEvent.Kind, included: Bool) {
        if included { hiddenKinds.remove(kind) } else { hiddenKinds.insert(kind) }
        defaults.set(hiddenKinds.map(\.rawValue).sorted(), forKey: "calendarHiddenKinds")
        alerts.removeAll { hiddenKinds.contains($0.event.kind) }
        nextMeeting = nil
        refresh()
    }

    func select(_ calendarIDs: [String], included: Bool) {
        var ids = selected ?? Set(calendars.map(\.id))
        if included { ids.formUnion(calendarIDs) } else { ids.subtract(calendarIDs) }
        nextMeeting = nil
        alerts.removeAll { !ids.contains($0.event.calendarID) }
        selected = ids
        defaults.set(ids.sorted(), forKey: "calendarSelection")
        refresh()
    }

    func setAlerts(_ value: Bool) {
        showAlerts = value
        defaults.set(value, forKey: "calendarStartAlerts")
        refresh()
    }

    func handleUpcoming(_ event: AgendaEvent) {
        guard visible else { return }
        if nextMeeting?.occurrence == event.occurrence {
            handledEarly.insert(event.occurrence)
            nextMeeting = nil
            refresh()
        } else if let alert = currentAlert, alert.event.occurrence == event.occurrence {
            dismissAlert(alert.id)
        }
    }

    func dismissAlert(_ id: UUID) {
        guard currentAlert?.id == id else { return }
        alerts.removeFirst()
        refresh()
    }

    // Consume each start time once, including ties and starts crossed during a refresh.
    private func process(_ events: [AgendaEvent], at now: Date) {
        guard visible else { return }
        let previousMeeting = nextMeeting
        let previousAlert = currentAlert?.id
        if showUpcoming {
            nextMeeting = events.first { !$0.allDay && $0.start > now && !handledEarly.contains($0.occurrence) }
        }
        // The meeting may have moved, changed link or been cancelled while queued.
        alerts = alerts.compactMap { alert in
            guard let updated = events.first(where: { $0.occurrence == alert.event.occurrence }),
                  !updated.allDay, updated.end > now else { return nil }
            return updated == alert.event ? alert : Alert(event: updated)
        }
        if showAlerts, let previous = checkedThrough {
            checkedThrough = max(previous, now)
            let due = events.filter {
                !$0.allDay && $0.start > previous && $0.start <= now && $0.end > now &&
                    !handledEarly.contains($0.occurrence)
            }
            alerts.append(contentsOf: due.map { Alert(event: $0) })
        }
        handledEarly = handledEarly.filter { $0.start > now }
        if previousMeeting != nextMeeting || previousAlert != currentAlert?.id { onAlertChange?() }
    }

    func setLeadMinutes(_ minutes: Int) {
        guard Self.leadRange.contains(minutes), minutes != leadMinutes else { return }
        leadMinutes = minutes
        defaults.set(minutes, forKey: "calendarLeadMinutes")
        onAlertChange?()
    }

    func minutesUntilMeeting(at date: Date) -> Int? {
        guard visible, showUpcoming, let nextMeeting else { return nil }
        let seconds = nextMeeting.start.timeIntervalSince(date)
        guard seconds > 0, seconds <= TimeInterval(leadMinutes * 60) else { return nil }
        return Int(ceil(seconds / 60))
    }

    func setUpcoming(_ value: Bool) {
        showUpcoming = value
        defaults.set(value, forKey: "calendarEventBadge")
        refresh()
    }

    func events(from start: Date, to end: Date) async -> [AgendaEvent] {
        guard visible else { return [] }
        let version = revision
        let events = await reader.events(from: start, to: end, selected: selected)
        guard !Task.isCancelled, version == revision, visible else { return [] }
        return events.filter { !hiddenKinds.contains($0.kind) }
    }

    func requestSync() async {
        guard visible, !refreshingSources else { return }
        refreshingSources = true
        await reader.refreshSources()
        refreshingSources = false
        // EventKit may finish syncing later. EKEventStoreChanged reloads those results.
        if visible { refresh() }
    }

    func refresh() {
        monitor?.cancel()
        access = reader.access
        revision &+= 1
        if !visible || !showUpcoming { nextMeeting = nil }
        if !enabled || access != .fullAccess { handledEarly.removeAll() }
        if !showAlerts || !enabled || access != .fullAccess { alerts.removeAll() }
        alerts.removeAll { $0.event.end <= Date() }
        if visible && showAlerts {
            let now = Date()
            checkedThrough = min(checkedThrough ?? now, now)
        } else {
            checkedThrough = nil
        }
        onAlertChange?()
        guard visible else { calendars = []; return }
        monitor = Task { [weak self, reader, selected, showUpcoming, showAlerts, hiddenKinds] in
            let choices = await reader.calendars()
            guard !Task.isCancelled else { return }
            self?.calendars = choices
            guard showUpcoming || showAlerts, !hiddenKinds.isSuperset(of: [.online, .timed]) else { return }
            while !Task.isCancelled {
                let now = Date()
                // Cover the longest lead time plus a day between idle refreshes.
                let tomorrow = now.addingTimeInterval(86400)
                let horizon = tomorrow.addingTimeInterval(TimeInterval(Self.leadRange.upperBound * 60))
                let start = min(self?.alerts.first?.event.start ?? now, self?.checkedThrough ?? now, now)
                let events = await reader.events(from: start, to: horizon, selected: selected)
                    .filter { !hiddenKinds.contains($0.kind) }
                guard !Task.isCancelled else { return }
                guard reader.access == .fullAccess else { self?.refresh(); return }
                let fetched = Date()
                self?.process(events, at: fetched)
                let startTime = events.first { !$0.allDay && $0.start > fetched }?.start ?? tomorrow
                let wake = min(startTime, self?.currentAlert?.event.end ?? tomorrow)
                try? await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow)))
            }
        }
    }
}
