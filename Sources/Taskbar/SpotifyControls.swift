import AppKit
import SwiftUI

struct SpotifyControls: View {
    @Environment(\.shelfPalette) private var palette
    let pid: pid_t
    @State private var sending = false
    @State private var error: String?

    private enum Command: UInt32 {
        case previous = 0x50726576 // Prev
        case playPause = 0x506C5073 // PlPs
        case next = 0x4E657874 // Next
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                control(.previous, "backward.end.fill", "Previous Track")
                control(.playPause, "playpause.fill", "Play or Pause")
                control(.next, "forward.end.fill", "Next Track")
            }
            .disabled(sending)
            if let error {
                Text(error).font(.caption2).foregroundStyle(palette.warning).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ command: Command, _ icon: String, _ label: String) -> some View {
        Button {
            sending = true
            error = nil
            Task {
                error = await Task.detached(priority: .userInitiated) { Self.send(command, to: pid) }.value
                sending = false
            }
        } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).frame(width: 32, height: 24)
        }
        .buttonStyle(ShelfButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    nonisolated static func isAvailable(for pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.spotify.client"
    }

    nonisolated private static func send(_ command: Command, to pid: pid_t) -> String? {
        guard isAvailable(for: pid) else { return "Spotify is no longer running." }
        let event = NSAppleEventDescriptor(
            eventClass: 0x73706679, // spfy
            eventID: command.rawValue,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: Int16(kAutoGenerateReturnID),
            transactionID: Int32(kAnyTransactionID)
        )
        let code: Int
        do {
            let reply = try event.sendEvent(options: .defaultOptions, timeout: 15)
            code = Int(reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0)
        } catch {
            code = (error as NSError).code
        }
        if code == 0 { return nil }
        if code == errAEEventNotPermitted { return "Allow Taskbar to control Spotify in Automation." }
        return "Spotify did not accept the playback command."
    }
}
