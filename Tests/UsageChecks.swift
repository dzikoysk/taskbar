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

    static func run() async throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[0]).path
        let code = try ExtensionResources.read("codex.js")
            .replacingOccurrences(of: "\"codex\", [\"app-server\"", with: "\"\(fixture)\", [\"app-server\"")
        let denied = await ExtensionWorker.run(.init(source: code, action: "render"))
        precondition(denied.item?.text == "–" && denied.observed.isEmpty, "\(denied)")
        let codex = await ExtensionWorker.run(.init(source: code, action: "render", grants: ["process:" + fixture]))
        precondition(codex.item?.text == "26%" && codex.item?.published != nil, "\(codex)")
        let legacy = await ExtensionWorker.run(.init(source: """
            taskbar.extension({name:"Legacy", render(){return {text:taskbar.usage.codex().detail}}})
            """, action: "render", published: ["codex": codex.item!.published!]))
        precondition(legacy.item?.text == "5h usage: 26%")
        let now = Date().timeIntervalSince1970
        let valid = #"{"used_percentage":13.6,"resets_at":\#(now + 600)}"#
        let week = #"{"used_percentage":7,"resets_at":\#(now + 86400)}"#
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = folder.appending(path: "Claude/plan-usage-history.json")
        let cache = folder.appending(path: "Taskbar/ClaudeUsage.json")
        for file in [history, cache] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
        }
        let source = try ExtensionResources.read("claude.js")
            .replacingOccurrences(of: "~/Library/Application Support", with: folder.path)
        func hook(_ short: String, _ long: String) -> ExtensionReply {
            let input = #"{"rate_limits":{"five_hour":\#(short),"seven_day":\#(long)},"other":"ignored"}"#
            return ScriptBridge(.init(source: source, action: "hook", payload: input)).evaluate()
        }
        let both = hook(valid, week)
        precondition(both.hookOutput == "Claude 5h usage: 14%" && both.hookData?.contains("ignored") == false, "\(both)")
        precondition(hook("{}", week).hookOutput == "Claude 7d usage: 7%")
        precondition(hook(valid, "false").hookOutput == "Claude 5h usage: 14%")
        precondition(hook("null", "null").hookData == nil)
        precondition(hook(#"{"used_percentage":101,"resets_at":\#(now + 30)}"#, "null").hookData == nil)
        precondition(hook("oops", "null").hookData == nil)
        func sample(_ age: Double, version: Int = 2) -> String {
            #"{"version":\#(version),"samples":[{"t":\#((now - age) * 1000),"u":{"fh":21,"sd":2}}]}"#
        }
        func read(_ data: String?, _ desktop: String?) -> ExtensionItem? {
            try! (data ?? "").write(to: cache, atomically: true, encoding: .utf8)
            try! (desktop ?? "").write(to: history, atomically: true, encoding: .utf8)
            let request = ExtensionRequest(source: source, action: "render", grants: ["files:read:" + folder.path + "/**"])
            let result = ScriptBridge(request).evaluate()
            precondition(result.error == nil && result.watches.count == 2, "\(result)")
            return result.item
        }
        let older = String(repeating: #",{"t":1,"u":{"fh":9}}"#, count: 220_000)
        let json = #"{"version":2,"samples":[{"t":\#((now - 60) * 1000),"u":{"fh":21}}\#(older)]}"#
        precondition(read(nil, json)?.text == "21%")
        precondition(read(both.hookData, sample(60))?.text == "14%")
        precondition(read(both.hookData, nil)?.text == "14%")
        precondition(read(nil, sample(60))?.text == "21%")
        precondition(read(nil, sample(3600))?.text == "–")
        precondition(read(nil, sample(890))?.text == "21%")
        precondition(read(nil, sample(901))?.text == "~21%")
        let desktop = read(nil, sample(120))!
        precondition(desktop.tooltip.contains("7d usage: 2%") && !desktop.tooltip.contains("Resets"))
        let cli = read(both.hookData, sample(20))!
        precondition(cli.tooltip.contains("7d usage: 7%") && cli.tooltip.components(separatedBy: "Resets").count == 3)
        let old = #"[{"percent":8,"minutes":300,"resetsAt":\#(now + 300),"observedAt":\#(now - 4000)}]"#
        precondition(read(old, nil)?.text == "–")
        precondition(read(old, sample(50))?.text == "21%")
        for bad in [sample(605000), sample(-3600), sample(60, version: 3), ""] {
            precondition(read(nil, bad)?.text == "–")
        }
        let mixed = #"[{"percent":90,"minutes":300,"resetsAt":\#(now - 60),"observedAt":\#(now - 120)},{"percent":7,"minutes":10080,"resetsAt":\#(now + 86400),"observedAt":\#(now)}]"#
        precondition(read(mixed, sample(180))?.text == "7%")
        precondition(read(mixed, sample(30))?.text == "21%")
        print("Usage plugins: verified CLI exchange, hooks, stale and expired samples, history fallback and legacy consumer.")
    }
}
