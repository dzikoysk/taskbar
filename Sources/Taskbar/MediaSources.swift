import Combine
import Foundation

struct MediaTarget: Codable, Equatable, Sendable {
    let bundleID: String
    let eventClass: String
    var artworkHost: String?

    var permission: String { "media:control:" + bundleID + ":" + eventClass }

    var code: UInt32? {
        guard eventClass.utf8.count == 4, eventClass.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return eventClass.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

struct ProviderTrack: Codable, Equatable, Sendable {
    struct Action: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let icon: String
        let label: String
    }
    enum Control: String, Codable, Sendable { case open, previous, playPause, next }
    var title: String?
    var artist: String?
    var playing: Bool
    var controls: Set<Control>?
    var buttons: [Action]?
    var artwork: String?

    var hasPlaybackControls: Bool { controls?.contains { $0 != .open } == true }

    var artworkURL: URL? { Self.validatedArtworkURL(artwork) }

    static func validatedArtworkURL(_ artwork: String?) -> URL? {
        guard let artwork, artwork.utf8.count <= 2048, let url = URL(string: artwork),
              url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
}

struct PlayerStyle {
    enum Position: String, CaseIterable { case left, right, above, below }
    enum TextOrder: String, CaseIterable {
        case title = "Title"
        case artistFirst = "Artist + title"
        case titleFirst = "Title + artist"

        static func initial(in defaults: UserDefaults) -> Self {
            defaults.object(forKey: "mediaArtist") as? Bool == false ? .title : .artistFirst
        }
    }

    var showTitle = true
    var text = TextOrder.artistFirst
    var position = Position.left
    var width: CGFloat?
    var iconLast = false
    var showIcon = true
    var cover = false
    var attachIcon = false
    var showPlayback = true
    var monochrome = false
    var accentLikes = false

    func hasButtons(_ track: ProviderTrack) -> Bool {
        (showPlayback && track.hasPlaybackControls) || track.buttons?.isEmpty == false
    }

    var iconBesideTitle: Bool { attachIcon && showTitle && showIcon }
}

struct MediaSession: Identifiable, Equatable {
    let id: String
    let name: String
    var track: ProviderTrack
    var target: MediaTarget?

    func label(order: PlayerStyle.TextOrder) -> String {
        guard let title = track.title, !title.isEmpty else { return name }
        guard order != .title, let author = track.artist, !author.isEmpty else { return title }
        return order == .artistFirst ? author + " · " + title : title + " · " + author
    }

    @MainActor static func ranked(_ sessions: [Self], by preferences: MediaPreferences, available: Set<String>) -> [Self] {
        let order = preferences.sorted(sessions.map(\.id))
        let pins = preferences.pins.intersection(available)
        return sessions.filter { pins.isEmpty || pins.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.track.playing != rhs.track.playing { return lhs.track.playing }
                return (order.firstIndex(of: lhs.id) ?? order.count) < (order.firstIndex(of: rhs.id) ?? order.count)
            }
    }
}

@MainActor
final class MediaPreferences: ObservableObject {
    static let shared = MediaPreferences()
    static let defaults = ["builtin.spotify"]
    private let store: UserDefaults
    @Published private(set) var order: [String]
    @Published private(set) var pins: Set<String>

    init(store: UserDefaults = .standard) {
        self.store = store
        let legacy = ["com.spotify.client": "builtin.spotify"]
        order = (store.stringArray(forKey: "mediaPriority") ?? Self.defaults).map { legacy[$0] ?? $0 }
        pins = Set((store.stringArray(forKey: "mediaPins") ?? []).map { legacy[$0] ?? $0 })
    }

    func togglePin(_ id: String) {
        if !pins.insert(id).inserted { pins.remove(id) }
        store.set(Array(pins), forKey: "mediaPins")
    }

    func reorder(_ ids: [String]) {
        order = ids
        store.set(ids, forKey: "mediaPriority")
    }

    func sorted(_ ids: [String]) -> [String] {
        let available = Set(ids)
        var seen = Set<String>()
        return (order + Self.defaults + ids.sorted()).filter { available.contains($0) && seen.insert($0).inserted }
    }
}
