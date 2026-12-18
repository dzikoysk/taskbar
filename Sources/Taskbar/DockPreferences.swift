import SwiftUI

struct DockPreferences: Codable, Equatable, Sendable {
    enum Edge: String, Codable, CaseIterable { case left, bottom, right }
    var edge: Edge
    var autoHide: Bool

    var revealDelay: Double?
    var noBouncing: Bool?

    enum Visibility: String, CaseIterable {
        case visible = "Visible"
        case automatic = "Auto-Hide"
        case hidden = "Always Hidden"
    }

    // macOS has no off switch. Defer pointer-triggered reveal for a day.
    static let hiddenDelay: Double = 86_400
    var visibility: Visibility {
        guard autoHide else { return .visible }
        return revealDelay == Self.hiddenDelay ? .hidden : .automatic
    }

    var summary: String { "\(edge.rawValue.capitalized), \(visibility.rawValue)" }

    private static let domain = "com.apple.dock"
    private static let delayKey = "autohide-delay"

    private static let bounceKey = "no-bouncing"

    static func readNoBouncing() throws -> Bool? {
        guard let value = CFPreferencesCopyValue(bounceKey as CFString, domain as CFString,
                                                 kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return nil }
        guard let flag = value as? Bool else {
            throw Failure(message: "Couldn’t read the Dock bounce setting.")
        }
        return flag
    }

    static func readDelay() throws -> Double? {
        guard CFPreferencesAppSynchronize(domain as CFString) else {
            throw Failure(message: "Couldn’t load the Dock reveal delay.")
        }
        guard let value = CFPreferencesCopyValue(delayKey as CFString, domain as CFString,
                                                 kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return nil }
        guard let seconds = (value as? NSNumber)?.doubleValue, seconds.isFinite else {
            throw Failure(message: "The Dock reveal delay isn’t a number.")
        }
        return seconds
    }

    // Startup should not launch System Events or request Automation access.
    static func hiddenState() throws -> (active: Bool, noBouncing: Bool?) {
        guard try readDelay() == hiddenDelay,
              CFPreferencesCopyValue("autohide" as CFString, domain as CFString,
                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool == true
        else { return (false, nil) }
        return (true, try readNoBouncing())
    }

    static func suppressBouncing() throws {
        guard try hiddenState().active else { return }
        try applyOverrides(revealDelay: hiddenDelay, noBouncing: true, bounceOnly: true)
    }

    private static func applyOverrides(revealDelay: Double?, noBouncing: Bool?, bounceOnly: Bool = false) throws {
        let delayChanged = try Self.readDelay() != revealDelay
        guard !bounceOnly || !delayChanged else { return }
        let bounceChanged = try Self.readNoBouncing() != noBouncing
        guard delayChanged || bounceChanged else { return }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: domain).first,
              dock.processIdentifier > 0 else {
            throw Failure(message: "Wait for the Dock to finish starting, then try again.")
        }
        if delayChanged {
            CFPreferencesSetValue(Self.delayKey as CFString, revealDelay.map { NSNumber(value: $0) },
                                  domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        if bounceChanged {
            CFPreferencesSetValue(Self.bounceKey as CFString, noBouncing.map { NSNumber(value: $0) },
                                  domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        guard CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              try Self.readDelay() == revealDelay, try Self.readNoBouncing() == noBouncing else {
            throw Failure(message: "macOS couldn’t save the Dock settings.")
        }
        guard kill(dock.processIdentifier, SIGTERM) == 0 else {
            throw Failure(message: "The Dock couldn’t restart. Sign out and back in to apply the settings.")
        }
    }

    // Only fixed enum values and booleans enter the script. Keep the Automation
    // prompt and System Events IPC off the main thread.
    static func system(_ target: Self?) async throws -> Self {
        try await Task.detached {
            let script = """
            with timeout of 10 seconds
                tell application "System Events" to tell dock preferences
                    \(target.map { "set screen edge to \($0.edge.rawValue)\nset autohide to \($0.autoHide)" } ?? "")
                    set side to "bottom"
                    if screen edge is left then set side to "left"
                    if screen edge is right then set side to "right"
                    return side & ":" & (autohide as text)
                end tell
            end timeout
            """
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let fields = result.components(separatedBy: ":")
            guard process.terminationStatus == 0, fields.count == 2,
                  let edge = Edge(rawValue: fields[0]), let hidden = Bool(fields[1]) else {
                throw Failure(message: result.contains("-1743")
                    ? "Allow Taskbar to control System Events in Privacy & Security → Automation, then try again."
                    : "Couldn’t read or change the Dock. Check Desktop & Dock in System Settings.")
            }
            if let target, target.edge == edge, target.autoHide == hidden {
                try applyOverrides(revealDelay: target.revealDelay, noBouncing: target.noBouncing)
            }
            return Self(edge: edge, autoHide: hidden, revealDelay: try readDelay(), noBouncing: try readNoBouncing())
        }.value
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

@MainActor
final class DockController: ObservableObject {
    typealias Settings = DockPreferences
    private let defaults: UserDefaults
    private let exchange: (Settings?) async throws -> Settings
    private static let key = "originalDockPreferences"
    // Separate from the original position backup so older backups and
    // custom delays changed outside Taskbar survive the first override.
    private static let delayKey = "dockDelayBeforeAlwaysHidden"
    private static let bounceKey = "dockNoBouncingBeforeAlwaysHidden"
    @Published private(set) var original: Settings?
    @Published private(set) var current: Settings?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    init(defaults: UserDefaults = .standard, exchange: @escaping (Settings?) async throws -> Settings = Settings.system) {
        self.defaults = defaults
        self.exchange = exchange
        original = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    // Only 0.6.1 saved the reveal delay without also handling icon bounces.
    func migrateAlwaysHidden(
        read: () throws -> (active: Bool, noBouncing: Bool?) = Settings.hiddenState,
        enable: () throws -> Void = Settings.suppressBouncing
    ) {
        let migrated = "didMigrateAlwaysHiddenBouncing"
        guard !defaults.bool(forKey: migrated) else { return }
        do {
            if original != nil, let backup = defaults.data(forKey: Self.delayKey),
               defaults.object(forKey: Self.bounceKey) == nil {
                _ = try JSONDecoder().decode(Double?.self, from: backup)
                let state = try read()
                if state.active && state.noBouncing != true {
                    defaults.set(try JSONEncoder().encode(state.noBouncing), forKey: Self.bounceKey)
                    do {
                        try enable()
                    } catch {
                        // Allow another attempt if the Dock wasn't available at login.
                        if let after = try? read(), after.noBouncing != true {
                            defaults.removeObject(forKey: Self.bounceKey)
                        }
                        throw error
                    }
                }
            }
            defaults.set(true, forKey: migrated)
        } catch {
            self.error = error.localizedDescription
        }
    }

    enum Action { case read, moveAndHide, edge(Settings.Edge), visibility(Settings.Visibility), restore }

    func perform(_ action: Action) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let before = try await exchange(nil)
            current = before
            var target = before
            let mode: Settings.Visibility?
            switch action {
            case .read: return
            case .moveAndHide:
                target.edge = .left
                mode = .automatic
            case .edge(let edge):
                target.edge = edge
                mode = nil
            case .visibility(let value): mode = value
            case .restore:
                guard let original else { return }
                target.edge = original.edge
                mode = original.visibility
            }
            if let mode {
                target.autoHide = mode != .visible
                if mode == .hidden {
                    if before.revealDelay != Settings.hiddenDelay {
                        defaults.set(try JSONEncoder().encode(before.revealDelay), forKey: Self.delayKey)
                    }
                    // Capture separately for users who already enabled the delay in 0.6.1.
                    if before.noBouncing != true {
                        defaults.set(try JSONEncoder().encode(before.noBouncing), forKey: Self.bounceKey)
                    }
                    target.revealDelay = Settings.hiddenDelay
                    target.noBouncing = true
                } else {
                    if before.revealDelay == Settings.hiddenDelay {
                        let saved = defaults.data(forKey: Self.delayKey)
                        target.revealDelay = try saved.flatMap { try JSONDecoder().decode(Double?.self, from: $0) }
                    }
                    if before.noBouncing == true, let saved = defaults.data(forKey: Self.bounceKey) {
                        target.noBouncing = try JSONDecoder().decode(Bool?.self, from: saved)
                    }
                }
            }
            if before != target {
                // A failed second write can leave the first one applied.
                if original == nil {
                    defaults.set(try JSONEncoder().encode(before), forKey: Self.key)
                    original = before
                }
                current = try await exchange(target)
                guard current == target else {
                    throw Settings.Failure(message: "macOS didn’t apply the Dock settings. Try again or restore the original settings.")
                }
            }
            if target.revealDelay != Settings.hiddenDelay {
                defaults.removeObject(forKey: Self.delayKey)
            }
            if target.noBouncing != true {
                defaults.removeObject(forKey: Self.bounceKey)
            }
            if case .restore = action {
                defaults.removeObject(forKey: Self.key)
                original = nil
            }
        } catch {
            current = nil
            self.error = error.localizedDescription
        }
    }
}

struct DockSettings: View {
    @ObservedObject var dock: DockController

    private func run(_ action: DockController.Action) {
        Task { await dock.perform(action) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("macOS Dock").font(.headline)
                if dock.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(dock.current == nil ? "Load Dock Settings…" : "Refresh") { run(.read) }
            }
            if let current = dock.current {
                HStack {
                    Picker("Position", selection: Binding(get: { current.edge }, set: { run(.edge($0)) })) {
                        ForEach(DockPreferences.Edge.allCases, id: \.self) { edge in
                            Text(edge.rawValue.capitalized).tag(edge)
                        }
                    }
                    .pickerStyle(.segmented).fixedSize()
                    Spacer()
                    Picker("Visibility", selection: Binding(get: { current.visibility }, set: { run(.visibility($0)) })) {
                        ForEach(DockPreferences.Visibility.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .fixedSize()
                }
                Text("Always Hidden delays edge reveal for 24 hours and turns off icon bouncing. Switching this mode on or off restarts the Dock.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("macOS may ask to let Taskbar control System Events. Changes apply across your Mac.")
                    .foregroundStyle(.secondary)
            }
            if let original = dock.original {
                HStack {
                    Button("Restore Original Dock") { run(.restore) }
                    Text(original.summary).foregroundStyle(.secondary)
                }
            }
            if let error = dock.error { Text(error).foregroundStyle(.orange) }
        }
        .font(.callout)
        .disabled(dock.busy)
    }
}
