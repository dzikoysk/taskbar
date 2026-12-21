import AppKit
import Combine

struct BrowserContext: Codable, Equatable, Sendable {
    var page = "folder"
    var directory: String?
    var selection: String?
    var folder: Bool?
    var tab: UUID
    var pane: String
    var split: Bool
    var tabs: Int
}

struct BrowserTools: Codable, Equatable, Sendable {
    struct Action: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        var icon: String?
        var placement: String?
    }
    struct Decoration: Codable, Equatable {
        let text: String
        var color: String?
        var tooltip: String?
    }
    struct Location: Codable, Equatable {
        let title: String
        let path: String
    }
    struct Notice: Codable, Equatable {
        let text: String
        let action: Action
        let dismiss: Action
    }
    var notice: Notice?
    var buttons: [Action] { [toolbar, notice?.action, notice?.dismiss].compactMap { $0 } }
    var toolbar: Action?
    var menu: [Action]?
    var decorations: [String: Decoration]?
    var location: Location?
    var titleSuffix: String?
    var preview: String?
}

struct BrowserPlugin: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    var tools: BrowserTools
}

enum BrowserMessage: Codable, Sendable {
    case ready
    case subscribe(Bool)
    case showTerminal(UUID)
    case context(UUID, BrowserContext)
    case tools(UUID, [BrowserPlugin])
    case action(UUID, String, String, String?)
}

// Only the nested Files.app and its containing Taskbar exchange messages.
// One connection per update gives each message a boundary and a kernel peer PID.
@MainActor final class BrowserChannel {
    nonisolated static let maxBytes = 1024 * 1024
    private let queue = DispatchQueue(label: "io.taskbar.files.messages", qos: .utility)
    private let outgoing = DispatchQueue(label: "io.taskbar.files.send", qos: .utility)
    private var listener: DispatchSourceRead?
    private var observer: AnyCancellable?
    private var peer: NSRunningApplication?
    private let expected: URL
    private let bundleID: String
    private let receive: (BrowserMessage?) -> Void

    init(host: Bool, receive: @escaping (BrowserMessage?) -> Void) {
        self.receive = receive
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        expected = host ? bundle.appending(path: "Contents/Helpers/Files.app/Contents/MacOS/Files") :
            bundle.deletingLastPathComponent().deletingLastPathComponent().appending(path: "MacOS/Taskbar")
        bundleID = host ? "io.taskbar.files" : "io.taskbar.app"
    }

    private func matches(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier == bundleID && app.executableURL?.resolvingSymlinksInPath().path == expected.path
    }

    func start() {
        guard listener == nil, let fd = Self.listen() else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { @Sendable in
            close(fd)
            unlink(Self.path(getpid()))
        }
        source.setEventHandler { @Sendable [weak self] in
            guard let (pid, message) = Self.read(fd) else { return }
            Task { @MainActor in
                guard let self, self.listener != nil, let app = NSRunningApplication(processIdentifier: pid),
                      self.matches(app) else { return }
                self.peer = app
                self.receive(message)
            }
        }
        listener = source
        source.resume()
        observer = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .sink { [weak self] _ in
                guard let self, self.peer?.isTerminated == true else { return }
                self.peer = nil
                self.receive(nil)
            }
        peer = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { matches($0) }
        send(.ready)
    }

    func stop() {
        observer = nil
        listener?.cancel()
        listener = nil
        peer = nil
    }

    func send(_ message: BrowserMessage) {
        guard let peer, !peer.isTerminated else { return }
        let pid = peer.processIdentifier
        outgoing.async { Self.write(message, to: pid) }
    }

    nonisolated static func path(_ pid: pid_t) -> String {
        NSTemporaryDirectory() + "taskbar-files-\(pid).sock"
    }

    private nonisolated static func address(_ pid: pid_t, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path(pid).utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(size)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, size) } }
    }

    nonisolated static func listen() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        unlink(path(getpid()))
        guard address(getpid(), { bind(fd, $0, $1) }) == 0, Darwin.listen(fd, 16) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private nonisolated static func identify(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue: pid))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        var one: Int32 = 1
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }
        return pid
    }

    nonisolated static func read(_ listener: Int32) -> (pid_t, BrowserMessage)? {
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard let pid = identify(fd) else { return nil }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 16384)
        while data.count <= maxBytes {
            let count = recv(fd, &bytes, bytes.count, 0)
            if count == 0, let message = try? JSONDecoder().decode(BrowserMessage.self, from: data) {
                return (pid, message)
            }
            guard count > 0 else { return nil }
            data.append(bytes, count: count)
        }
        return nil
    }

    nonisolated static func write(_ message: BrowserMessage, to pid: pid_t) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard address(pid, { connect(fd, $0, $1) }) == 0, identify(fd) == pid else { return }
        data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.send(fd, start.advanced(by: offset), bytes.count - offset, 0)
                guard sent > 0 else { return }
                offset += sent
            }
        }
        // Keep the peer PID available until the receiver accepts the connection.
        shutdown(fd, SHUT_WR)
        var byte: UInt8 = 0
        _ = recv(fd, &byte, 1, 0)
    }
}
