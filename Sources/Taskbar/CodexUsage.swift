import Darwin
import Foundation

enum CodexUsage {
    static func read() -> UsageReading? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let binaries = [
            home.appending(path: ".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ]
        guard let binary = binaries.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
        return request(from: binary) { UsageOptions().codex }
    }

    static func request(from binary: URL, enabled: () -> Bool) -> UsageReading? {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = binary
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let outputFD = output.fileHandleForReading.fileDescriptor
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
              fcntl(outputFD, F_SETFL, O_NONBLOCK) != -1 else { return nil }
        guard !Task.isCancelled, enabled() else { return nil }
        do { try process.run() } catch { return nil }
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }

        func send(_ requests: [String]) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
        }

        do { try send([#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"taskbar","version":"0.1.0"}}}"#]) }
        catch { return nil }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var source = pollfd(fd: outputFD, events: Int16(POLLIN), revents: 0)
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        let newline = UInt8(ascii: "\n")
        // Bound memory per JSONL record. A large notification must not abort
        // the request or let its suffix be interpreted as a separate reply.
        let recordBudget = 64 * 1024
        var skipping = false
        var initialized = false
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, !Task.isCancelled else { return nil }
            let ready = poll(&source, 1, min(250, Int32((remaining * 1000).rounded(.up))))
            if ready == 0 || (ready == -1 && errno == EINTR) { continue }
            guard ready > 0 else { return nil }
            let length = Darwin.read(outputFD, &chunk, 4096)
            if length == -1, errno == EAGAIN || errno == EINTR { continue }
            guard length > 0 else { return nil }
            buffer.append(contentsOf: chunk.prefix(length))
            while let end = buffer.firstIndex(of: newline) {
                if skipping || end - buffer.startIndex > recordBudget {
                    buffer.removeSubrange(...end)
                    skipping = false
                    continue
                }
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                if !initialized, let response = try? JSONDecoder().decode(InitializeResponse.self, from: line), response.id == 1 {
                    guard response.result != nil, !Task.isCancelled, enabled() else { return nil }
                    do { try send([#"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read"}"#]) }
                    catch { return nil }
                    initialized = true
                    continue
                }
                guard initialized, let response = try? JSONDecoder().decode(CodexResponse.self, from: line), response.id == 2 else { continue }
                let primary = response.result?.rateLimits.primary
                return primary.flatMap { limit in
                    limit.windowDurationMins.map { UsageReading(percent: limit.usedPercent, minutes: $0, resetsAt: limit.resetsAt) }
                }
            }
            if skipping || buffer.count > recordBudget {
                buffer.removeAll(keepingCapacity: true)
                skipping = true
            }
        }
    }

    private struct InitializeResponse: Decodable {
        struct Result: Decodable {}
        let id: Int?
        let result: Result?
    }

    private struct CodexResponse: Decodable {
        struct Result: Decodable {
            struct RateLimits: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double
                    let windowDurationMins: Int?
                    let resetsAt: TimeInterval?
                }
                let primary: Window?
            }
            let rateLimits: RateLimits
        }
        let id: Int?
        let result: Result?
    }
}
