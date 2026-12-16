import SwiftUI

struct DockPreferences: Codable, Equatable, Sendable {
    enum Edge: String, Codable, CaseIterable { case left, bottom, right }
    var edge: Edge
    var autoHide: Bool

    var summary: String { "\(edge.rawValue.capitalized), \(autoHide ? "auto-hide on" : "always visible")" }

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
            return Self(edge: edge, autoHide: hidden)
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
    @Published private(set) var original: Settings?
    @Published private(set) var current: Settings?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    init(defaults: UserDefaults = .standard, exchange: @escaping (Settings?) async throws -> Settings = Settings.system) {
        self.defaults = defaults
        self.exchange = exchange
        original = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    enum Action { case read, moveAndHide, edge(Settings.Edge), hide(Bool), restore }

    func perform(_ action: Action) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let before = try await exchange(nil)
            current = before
            var target = before
            switch action {
            case .read: return
            case .moveAndHide: target = Settings(edge: .left, autoHide: true)
            case .edge(let edge): target.edge = edge
            case .hide(let value): target.autoHide = value
            case .restore:
                guard let original else { return }
                target = original
            }
            if before != target {
                // A failed second write can leave the first one applied.
                if original == nil {
                    defaults.set(try JSONEncoder().encode(before), forKey: Self.key)
                    original = before
                }
                current = try await exchange(target)
                guard current == target else {
                    throw Settings.Failure(message: "macOS didn’t apply both Dock settings. Try again or restore the original settings.")
                }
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
                    .pickerStyle(.segmented).frame(width: 254)
                    Spacer()
                    Toggle("Automatically hide Dock", isOn: Binding(get: { current.autoHide }, set: { run(.hide($0)) }))
                        .toggleStyle(.switch).controlSize(.small)
                }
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
