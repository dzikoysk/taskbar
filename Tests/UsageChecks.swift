import Foundation

enum UsageChecks {
    // Run this same test executable as a local stand-in for the Codex CLI.
    static func respondToClient() {
        guard readLine()?.contains(#""method":"initialize""#) == true else { return }
        FileHandle.standardOutput.write(Data("{\"id\":1,\"result\":{}}\n".utf8))
        guard readLine()?.contains(#""method":"initialized""#) == true,
              readLine()?.contains(#""method":"account/rateLimits/read""#) == true else { return }
        let payload = String(repeating: "x", count: 80_000)
        let notification = #"{"method":"notice","params":"\#(payload)"}"#
        FileHandle.standardOutput.write(Data((notification + "\n").utf8))
        let response = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":26,"windowDurationMins":300}}}}"#
        FileHandle.standardOutput.write(Data((response + "\n").utf8))
    }

    static func run() {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[0])
        precondition(CodexUsage.request(from: fixture) { true }?.formatted == "26%")
        var permissionChecks = 0
        let cancelled = CodexUsage.request(from: fixture) {
            permissionChecks += 1
            return permissionChecks == 1
        }
        precondition(permissionChecks == 2 && cancelled == nil)
        precondition(CodexUsage.request(from: fixture) { false } == nil)
        print("Codex: verified command exchange and opt-out before launch and during initialization.")
        let now = Date().timeIntervalSince1970
        let valid = #"{"used_percentage":13.6,"resets_at":\#(now + 600)}"#
        let week = #"{"used_percentage":7,"resets_at":\#(now + 86400)}"#
        func readings(_ short: String, _ long: String) -> [UsageReading] {
            let input = #"{"rate_limits":{"five_hour":\#(short),"seven_day":\#(long)},"other":"ignored"}"#
            return ClaudeUsage.statusReadings(Data(input.utf8))
        }
        let both = readings(valid, week)
        precondition(both.map(\.formatted) == ["14%", "7%"])
        precondition(readings("{}", week).first?.minutes == 10080)
        precondition(readings(valid, "false").first?.minutes == 300)
        precondition(readings("null", "null").isEmpty)
        precondition(readings(#"{"used_percentage":101,"resets_at":\#(now + 30)}"#, "null").isEmpty)
        precondition(ClaudeUsage.statusReadings(Data("oops".utf8)).isEmpty)

        func sample(_ age: Double, version: Int = 2) -> Data {
            let json = #"{"version":\#(version),"samples":[{"t":\#((now - age) * 1000),"u":{"fh":21,"sd":2}}]}"#
            return Data(json.utf8)
        }
        func read(_ cache: Data?, _ history: Data?) -> UsageReading? {
            ClaudeUsage.snapshot(cache: cache, history: history)?.current.first
        }
        let history = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: history) }
        let older = String(repeating: #",{"t":1,"u":{"fh":9}}"#, count: 220_000)
        let json = #"{"version":2,"samples":[{"t":\#((now - 60) * 1000),"u":{"fh":21}}\#(older)]}"#
        try! Data(json.utf8).write(to: history)
        precondition(ClaudeUsage.read(cache: history.deletingLastPathComponent(), history: history)?.current.first?.percent == 21)
        let encoder = JSONEncoder()
        let cached = try! encoder.encode(both)
        precondition(read(cached, sample(60))?.percent == 13.6)
        precondition(read(cached, nil)?.formatted == "14%")
        precondition(read(nil, sample(60))?.percent == 21)
        precondition(read(nil, sample(3600)) == nil)
        precondition(!ClaudeUsage.Snapshot.stale(read(nil, sample(890))!))
        precondition(ClaudeUsage.Snapshot.stale(read(nil, sample(901))!))
        let desktop = ClaudeUsage.snapshot(cache: nil, history: sample(120))!.current
        precondition(desktop.map(\.percent) == [21, 2])
        precondition(!ClaudeUsage.Snapshot.detail(desktop).contains("Resets"))
        let code = ClaudeUsage.snapshot(cache: cached, history: sample(20))!.current
        precondition(code.map(\.percent) == [13.6, 7])
        precondition(ClaudeUsage.Snapshot.detail(code).components(separatedBy: "Resets").count == 3)
        let old = UsageReading(percent: 8, minutes: 300, resetsAt: now + 300, observedAt: now - 4000)
        precondition(read(try! encoder.encode([old]), nil) == nil)
        precondition(read(try! encoder.encode([old]), sample(50))?.percent == 21)
        precondition(read(nil, sample(605_000)) == nil)
        precondition(read(nil, sample(-3600)) == nil)
        precondition(read(nil, sample(60, version: 3)) == nil)
        precondition(read(Data(), Data()) == nil)
        let expired = UsageReading(percent: 90, minutes: 300, resetsAt: now - 60, observedAt: now - 120)
        let mixed = try! encoder.encode([expired, both[1]])
        precondition(read(mixed, sample(180))?.percent == 7)
        precondition(read(mixed, sample(30))?.percent == 21)
        precondition(read(try! encoder.encode([expired]), nil) == nil)
        print("Usage: verified short and weekly limits, resets, history fallback and malformed input.")
    }
}
