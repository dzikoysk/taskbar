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
    static var cache: URL {
        URL.applicationSupportDirectory.appending(path: "Taskbar/ClaudeUsage.json")
    }

    struct Snapshot: Codable, Equatable, Sendable {
        let readings: [UsageReading]

        var current: [UsageReading] {
            let now = Date().timeIntervalSince1970
            return readings.filter {
                guard let date = $0.observedAt else { return false }
                return $0.isCurrent && (0..<3600).contains(now - date)
            }
        }

        static func stale(_ reading: UsageReading) -> Bool {
            Date().timeIntervalSince1970 - (reading.observedAt ?? 0) >= 900
        }

        static func detail(_ readings: [UsageReading]) -> String {
            readings.map { reading in
                let source = reading.resetsAt == nil ? "Desktop" : "Claude Code"
                let value = (stale(reading) ? "~" : "") + reading.formatted
                var line = "\(reading.window) usage: \(value)"
                if let reset = reading.resetsAt {
                    let date = Date(timeIntervalSince1970: reset)
                    line += " · Resets " + date.formatted(date: .abbreviated, time: .shortened)
                }
                if let observed = reading.observedAt {
                    let date = Date(timeIntervalSince1970: observed)
                    line += " · \(source) at " + date.formatted(date: .omitted, time: .shortened)
                }
                return line
            }.joined(separator: "\n")
        }
    }

    static var history: URL { URL.applicationSupportDirectory.appending(path: "Claude/plan-usage-history.json") }

    static func read(cache: URL = ClaudeUsage.cache, history: URL = ClaudeUsage.history) -> Snapshot? {
        return snapshot(cache: load(cache, maxBytes: 4096), history: load(history))
    }

    private static func load(_ file: URL, maxBytes: Int? = nil) -> Data? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= (maxBytes ?? Int.max) else { return nil }
        return try? Data(contentsOf: file, options: .mappedIfSafe)
    }

    static func snapshot(cache: Data?, history: Data?) -> Snapshot? {
        let limits = cache.flatMap { try? JSONDecoder().decode([UsageReading].self, from: $0) } ?? []
        let known = limits.filter { [300, 10080].contains($0.minutes) && $0.resetsAt != nil }
        let desktop = history.map { desktopReadings($0, known: known) } ?? []
        let candidates = Snapshot(readings: known + desktop).current
        // Newest sample per window. On ties keep Code's precise reset time.
        let readings = [300, 10080].compactMap { minutes in
            candidates.filter { $0.minutes == minutes }.max { ($0.observedAt ?? 0) < ($1.observedAt ?? 0) }
        }
        return readings.isEmpty ? nil : Snapshot(readings: readings)
    }

    private static func desktopReadings(_ data: Data, known: [UsageReading]) -> [UsageReading] {
        struct History: Decodable {
            struct Sample: Decodable {
                struct Usage: Decodable { let fh: Double?; let sd: Double? }
                let t: Double
                let u: Usage
            }
            enum CodingKeys: CodingKey { case version, samples }
            var latest: Sample?

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                guard try fields.decode(Int.self, forKey: .version) == 2 else { return }
                var samples = try fields.nestedUnkeyedContainer(forKey: .samples)
                while !samples.isAtEnd {
                    let sample = try samples.decode(Sample.self)
                    if sample.t > (latest?.t ?? -.infinity) { latest = sample }
                }
            }
        }
        guard let sample = try? JSONDecoder().decode(History.self, from: data).latest else { return [] }
        let timestamp = sample.t / 1000
        var readings: [UsageReading] = []
        // Desktop only reports samples. Never invent a reset time for them.
        for (minutes, value) in [(300, sample.u.fh), (10080, sample.u.sd)] {
            guard let value, (0...100).contains(value) else { continue }
            if known.contains(where: {
                $0.minutes == minutes && !$0.isCurrent && ($0.resetsAt ?? 0) > timestamp
            }) { continue }
            readings.append(UsageReading(percent: value, minutes: minutes, resetsAt: nil, observedAt: timestamp))
        }
        return readings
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
