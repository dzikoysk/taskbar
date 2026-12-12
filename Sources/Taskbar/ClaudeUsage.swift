import Foundation

struct UsageReading: Codable, Equatable, Sendable {
    let percent: Double
    let minutes: Int
    let resetsAt: TimeInterval?
    var observedAt: TimeInterval?

    var isCurrent: Bool {
        percent.isFinite && (0...100).contains(percent) && minutes > 0 &&
            (resetsAt.map { $0 > Date().timeIntervalSince1970 } ?? true)
    }

    var formatted: String { "\(Int(percent.rounded()))%" }
    var window: String { minutes == 10080 ? "7d" : minutes.isMultiple(of: 60) ? "\(minutes / 60)h" : "\(minutes)m" }
    var detail: String {
        let value = "\(window) usage: \(formatted)"
        guard let observedAt else { return value }
        let date = Date(timeIntervalSince1970: observedAt)
        return "\(value) · Last reported \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}

enum ClaudeUsage {
    private static var cache: URL {
        URL.applicationSupportDirectory.appending(path: "Taskbar/ClaudeUsage.json")
    }

    static func read() -> UsageReading? {
        let history = URL.applicationSupportDirectory.appending(path: "Claude/plan-usage-history.json")
        return preferredReading(cache: load(cache, maxBytes: 4096), history: load(history, maxBytes: 4_194_304))
    }

    private static func load(_ file: URL, maxBytes: Int) -> Data? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= maxBytes else { return nil }
        return try? Data(contentsOf: file)
    }

    static func preferredReading(cache: Data?, history: Data?) -> UsageReading? {
        let limits = cache.flatMap { try? JSONDecoder().decode([UsageReading].self, from: $0) } ?? []
        var readings = limits.filter { [300, 10080].contains($0.minutes) && $0.resetsAt != nil }
        if let history, let sample = desktopReading(history, known: readings) {
            readings.append(sample)
        }
        return readings.filter(\.isCurrent).sorted {
            if $0.minutes != $1.minutes { return $0.minutes < $1.minutes }
            return ($0.observedAt ?? 0) > ($1.observedAt ?? 0)
        }.first
    }

    private static func desktopReading(_ data: Data, known: [UsageReading]) -> UsageReading? {
        struct History: Decodable {
            struct Sample: Decodable {
                struct Usage: Decodable { let fh: Double?; let sd: Double? }
                let t: Double
                let u: Usage
            }
            let version: Int
            let samples: [Sample]
        }
        guard let history = try? JSONDecoder().decode(History.self, from: data), history.version == 2,
              let sample = history.samples.max(by: { $0.t < $1.t }) else { return nil }
        let timestamp = sample.t / 1000
        let age = Date().timeIntervalSince1970 - timestamp
        // Desktop only reports samples. Never invent a reset time for them.
        for (minutes, value) in [(300, sample.u.fh), (10080, sample.u.sd)] {
            guard let value, (0...100).contains(value), age >= 0, age < Double(minutes * 60) else { continue }
            if known.contains(where: {
                $0.minutes == minutes && !$0.isCurrent && ($0.resetsAt ?? 0) > timestamp
            }) { continue }
            return UsageReading(percent: value, minutes: minutes, resetsAt: nil, observedAt: timestamp)
        }
        return nil
    }

    static func statusReadings(_ input: Data) -> [UsageReading] {
        struct Payload: Decodable {
            struct Limits: Decodable {
                struct Window: Decodable {
                    let used_percentage: Double
                    let resets_at: TimeInterval
                }
                let five_hour: Window?
                let seven_day: Window?

                enum CodingKeys: CodingKey { case five_hour, seven_day }

                init(from decoder: Decoder) throws {
                    let values = try decoder.container(keyedBy: CodingKeys.self)
                    five_hour = try? values.decode(Window.self, forKey: .five_hour)
                    seven_day = try? values.decode(Window.self, forKey: .seven_day)
                }
            }
            let rate_limits: Limits?
        }
        guard let limits = (try? JSONDecoder().decode(Payload.self, from: input))?.rate_limits else { return [] }
        var readings: [UsageReading] = []
        for (minutes, limit) in [(300, limits.five_hour), (10080, limits.seven_day)] {
            guard let limit else { continue }
            let reading = UsageReading(percent: limit.used_percentage, minutes: minutes, resetsAt: limit.resets_at,
                                       observedAt: Date().timeIntervalSince1970)
            if reading.isCurrent { readings.append(reading) }
        }
        return readings
    }

    static func recordStatus() {
        let readings = statusReadings(FileHandle.standardInput.readDataToEndOfFile())
        guard let reading = readings.first else { return }
        do {
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(readings).write(to: cache, options: .atomic)
        } catch {
            fputs("Taskbar could not save Claude usage.\n", stderr)
        }
        print("Claude \(reading.window) usage: \(reading.formatted)")
    }
}
