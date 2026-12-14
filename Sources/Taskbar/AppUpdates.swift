import AppKit
import SwiftUI

@MainActor
final class AppUpdates: ObservableObject {
    static let releases = URL(string: "https://github.com/dzikoysk/taskbar/releases")!
    private let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/TaskbarUpdater")
    private var session: (process: Process, input: FileHandle)?
    @Published private(set) var error: String?
    @Published var preferences = UpdateRequest(defaults: .standard) {
        didSet {
            guard preferences != oldValue else { return }
            UserDefaults.standard.set(preferences.mode.rawValue, forKey: "updateMode")
            UserDefaults.standard.set(preferences.channel.rawValue, forKey: "updateChannel")
            startIfNeeded()
        }
    }

    var available: Bool {
        Bundle.main.infoDictionary?["SUPublicEDKey"] != nil &&
            FileManager.default.isExecutableFile(atPath: helper.path)
    }

    func startIfNeeded() {
        if available && (preferences.mode != .manual || session != nil) { send(preferences) }
    }

    func check() {
        guard available else { NSWorkspace.shared.open(Self.releases); return }
        var request = preferences
        request.checkNow = true
        send(request)
    }

    private func send(_ request: UpdateRequest) {
        error = nil
        do {
            if session?.process.isRunning != true {
                let process = Process()
                let pipe = Pipe()
                let writer = pipe.fileHandleForWriting
                guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw CocoaError(.fileWriteUnknown) }
                process.executableURL = helper
                process.standardInput = pipe
                process.terminationHandler = { [weak self] finished in
                    Task { @MainActor in
                        guard let self, self.session?.process === finished else { return }
                        self.session = nil
                        if finished.terminationStatus != 0 { self.showFailure() }
                    }
                }
                try process.run()
                session = (process, writer)
            }
            guard let session else { throw CocoaError(.fileWriteUnknown) }
            var line = try JSONEncoder().encode(request)
            line.append(10)
            try session.input.write(contentsOf: line)
        } catch {
            session = nil
            showFailure()
        }
    }

    private func showFailure() {
        error = "Couldn’t start the updater. Try again or open GitHub Releases."
    }
}

struct UpdateSettings: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Local build"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Taskbar").font(.title2.bold())
                        if Bundle.main.infoDictionary?["TaskbarDevelopment"] as? Bool == true {
                            Text("DEV").font(.caption.bold()).foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    Text("Version \(version) (build \(build))").foregroundStyle(.secondary)
                }
                Spacer()
                if updates.available {
                    Button("Check for Updates…", action: updates.check)
                }
            }
            Divider()
            if updates.available {
                Picker("Release channel", selection: $updates.preferences.channel) {
                    Text("Stable").tag(UpdateRequest.Channel.stable)
                    Text("Beta").tag(UpdateRequest.Channel.beta)
                }
                .pickerStyle(.segmented).fixedSize()
                Toggle("Check for updates daily", isOn: Binding(
                    get: { updates.preferences.mode != .manual },
                    set: { updates.preferences.mode = $0 ? .notify : .manual }
                ))
                Toggle("Download and install updates automatically", isOn: Binding(
                    get: { updates.preferences.mode == .install },
                    set: { updates.preferences.mode = $0 ? .install : .notify }
                ))
                .disabled(updates.preferences.mode == .manual)
                Text("Taskbar checks GitHub Releases while running. Sparkle verifies the update signature before installation. Automatic updates normally install when you quit.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Changes apply to future checks. To cancel a pending install, choose Check for Updates, then Skip This Version before quitting.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error = updates.error { Text(error).foregroundStyle(.red) }
            } else {
                Text("This copy was built from source without Sparkle. Rebuild from source to keep local changes, or install a release to enable automatic updates.")
            }
            Link("GitHub Releases", destination: AppUpdates.releases)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
