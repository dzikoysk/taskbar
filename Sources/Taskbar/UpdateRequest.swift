import Foundation

struct UpdateRequest: Codable, Equatable {
    enum Mode: String, Codable { case manual, notify, install }
    enum Channel: String, Codable { case stable, beta }

    var mode: Mode = .manual
    var channel: Channel = .stable
    var checkNow = false

    init(defaults: UserDefaults) {
        mode = defaults.string(forKey: "updateMode").flatMap(Mode.init) ?? .manual
        channel = defaults.string(forKey: "updateChannel").flatMap(Channel.init) ?? .stable
    }
}
