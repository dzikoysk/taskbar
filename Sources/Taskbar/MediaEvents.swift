import AppKit
import Combine

/// A separate subscription per provider gives late subscribers the initial output state.
@MainActor
final class MediaEvents {
    private struct Key: Hashable {
        let plugin: String
        let event: String
    }

    private var subscriptions = [Key: AnyCancellable]()
    private let mixer = AudioMixer.shared

    func sync(_ plugins: [InstalledExtension], deliver: @escaping (String, String, String) -> Void) {
        var wanted = Set<Key>()
        for plugin in plugins where plugin.enabled {
            for event in plugin.events where event.hasPrefix("audio:") || event.hasPrefix("notification:") || event.hasPrefix("exit:") {
                guard plugin.requiredAccess.contains("events:" + event) else { continue }
                wanted.insert(Key(plugin: plugin.id, event: event))
            }
        }
        subscriptions = subscriptions.filter { wanted.contains($0.key) }
        mixer.watchPlayback(wanted.contains { $0.event.hasPrefix("audio:") })
        for key in wanted where subscriptions[key] == nil {
            let name = String(key.event.drop(while: { $0 != ":" }).dropFirst())
            guard !name.isEmpty else { continue }
            if key.event.hasPrefix("audio:") {
                subscriptions[key] = mixer.$applications
                    .map { apps in apps.contains { $0.id == name } }
                    .removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { active in deliver(key.plugin, key.event, active ? "true" : "false") }
            } else if key.event.hasPrefix("exit:") {
                subscriptions[key] = NSWorkspace.shared.notificationCenter
                    .publisher(for: NSWorkspace.didTerminateApplicationNotification)
                    .receive(on: RunLoop.main)
                    .filter { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == name }
                    .sink { _ in deliver(key.plugin, key.event, "") }
            } else {
                subscriptions[key] = DistributedNotificationCenter.default().publisher(for: Notification.Name(name))
                    .receive(on: RunLoop.main)
                    .compactMap { Self.payload($0) }
                    .sink { deliver(key.plugin, key.event, $0) }
            }
        }
    }

    // Distributed notifications are untrusted. Never pass nested objects or binary artwork.
    nonisolated static func payload(_ note: Notification) -> String? {
        var fields = [String: Any]()
        for (key, value) in note.userInfo ?? [:] {
            guard let name = key as? String, name.utf8.count <= 128 else { continue }
            if let text = value as? String { fields[name] = String(text.prefix(512)) }
            else if let number = value as? NSNumber, number.doubleValue.isFinite { fields[name] = number }
            if fields.count == 32 { break }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields), data.count <= 16384 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func stop() {
        subscriptions.removeAll()
        mixer.watchPlayback(false)
    }
}
