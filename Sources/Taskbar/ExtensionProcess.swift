import Foundation
import Darwin
import Synchronization

// One child per handle. No implicit shell. The caller must explicitly grant
// process access, which is equivalent to trusting the plugin with this account.
final class ExtensionProcess {
    private static let running = Mutex<[Int32: Process]>([:])

    static func stopAll() {
        running.withLock { children in
            for (pid, child) in children where child.isRunning { kill(pid, SIGKILL) }
        }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var ended = false
    private var skipping = false
    private let deadline: TimeInterval

    init(_ command: String, arguments: [String], timeout: Double) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = command.hasPrefix("/") ? [command] :
            [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].map { $0 + "/" + command }
        guard !command.isEmpty, command.hasPrefix("/") || !command.contains("/"),
              let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw ScriptFailure("Executable unavailable")
        }
        deadline = ProcessInfo.processInfo.systemUptime + timeout
        process.executableURL = URL(fileURLWithPath: path)
        process.currentDirectoryURL = home
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        let reader = output.fileHandleForReading.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1, fcntl(reader, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writer, F_SETFL, O_NONBLOCK) != -1 else { throw ScriptFailure("Cannot configure pipes") }
        try Self.running.withLock { children in
            try process.run()
            children[process.processIdentifier] = process
        }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning {
            process.terminate()
            for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        Self.running.withLock { $0[process.processIdentifier] = nil }
    }

    func write(_ value: String) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        let reader = output.fileHandleForReading.fileDescriptor
        try Data(value.utf8).withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw ScriptFailure("Process write timed out") }
                var fds = [pollfd(fd: fd, events: Int16(POLLOUT), revents: 0),
                           pollfd(fd: ended ? -1 : reader, events: Int16(POLLIN), revents: 0)]
                let ready = poll(&fds, 2, 100)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw ScriptFailure("Process write failed") }
                if fds[1].revents != 0 {
                    try fill()
                    guard buffer.count <= 1_048_576 else { throw ScriptFailure("Process output exceeds 1 MB") }
                }
                if fds[0].revents == 0 { continue }
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n == -1 && (errno == EAGAIN || errno == EINTR) { continue }
                guard n > 0 else { throw ScriptFailure("Process input closed") }
                offset += n
            }
        }
    }

    private func fill() throws {
        let fd = output.fileHandleForReading.fileDescriptor
        var source = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw ScriptFailure("Process timed out") }
            let ready = poll(&source, 1, min(250, Int32((remaining * 1000).rounded(.up))))
            if ready == 0 || (ready == -1 && errno == EINTR) { continue }
            guard ready > 0 else { throw ScriptFailure("Process read failed") }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count == -1 && (errno == EAGAIN || errno == EINTR) { continue }
            guard count >= 0 else { throw ScriptFailure("Process read failed") }
            if count == 0 { ended = true }
            buffer.append(contentsOf: chunk.prefix(count))
            return
        }
    }

    func line() throws -> String? {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                if skipping || line.count > 65536 { skipping = false; continue }
                return String(decoding: line, as: UTF8.self)
            }
            if buffer.count > 65536 { buffer.removeAll(); skipping = true }
            if ended {
                guard !buffer.isEmpty, !skipping else { return nil }
                defer { buffer.removeAll() }
                return String(decoding: buffer, as: UTF8.self)
            }
            try fill()
        }
    }

    func finish() throws -> [String: Any] {
        try input.fileHandleForWriting.close()
        while !ended {
            try fill()
            guard buffer.count <= 1_048_576 else { throw ScriptFailure("Process output exceeds 1 MB") }
        }
        while process.isRunning {
            if ProcessInfo.processInfo.systemUptime >= deadline { throw ScriptFailure("Process timed out") }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return ["stdout": String(decoding: buffer, as: UTF8.self), "status": Int(process.terminationStatus)]
    }
}
