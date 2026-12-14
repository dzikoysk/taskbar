import Foundation
import IOKit.ps
import JavaScriptCore
import Synchronization

struct ExtensionManifest: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let author: String
    let permissions: [String]
    let seconds: Int
    let settings: [String: String]
    let icon: String
    let clickable: Bool
}

struct ExtensionItem: Codable, Equatable, Sendable {
    struct MenuItem: Codable, Equatable, Sendable {
        let id: String
        let title: String
    }

    let text: String
    let icon: String
    let tooltip: String
    let color: String?
    let badge: Bool?
    let menu: [MenuItem]
    let popover: String?
}

struct ExtensionRequest: Codable, Sendable {
    let source: String
    let action: String
    var settings: [String: String] = [:]
    var storage: [String: String] = [:]
    var codex: UsageReading?
    var claude: ClaudeUsage.Snapshot?
}

struct ExtensionReply: Codable, Sendable {
    var manifest: ExtensionManifest?
    var item: ExtensionItem?
    var error: String?
    var log: [String] = []
    var observed: Set<String> = []
    var storage: [String: String] = [:]
    var openURL: URL?
}

enum ExtensionResources {
    static var directory: URL {
        #if TASKBAR_BUNDLE
        return Bundle.main.bundleURL.appending(path: "Contents/Resources/Extensions")
        #else
        if Bundle.main.bundleURL.pathExtension == "app", let root = Bundle.main.resourceURL {
            return root.appending(path: "Extensions")
        }
        // SwiftPM and the desktop check executable run from the source checkout.
        return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/Extensions")
        #endif
    }

    static func read(_ name: String) throws -> String {
        try String(contentsOf: directory.appending(path: name), encoding: .utf8)
    }
}

// One short-lived process per invocation. A hung JS loop must never block the bar.
enum ExtensionWorker {
    static func main() {
        signal(SIGALRM, SIG_DFL)
        alarm(8)
        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let request = try JSONDecoder().decode(ExtensionRequest.self, from: input)
            let result = ScriptBridge(request).evaluate()
            let bytes = try JSONEncoder().encode(result)
            guard bytes.count <= 256 * 1024 else { throw ScriptFailure("Result exceeds 256 KB") }
            try FileHandle.standardOutput.write(contentsOf: bytes)
        } catch {
            if let data = try? JSONEncoder().encode(ExtensionReply(error: error.localizedDescription)) {
                try? FileHandle.standardOutput.write(contentsOf: data)
            }
        }
    }

    @concurrent static func run(_ request: ExtensionRequest) async -> ExtensionReply {
        let process = Process()
        return await withTaskCancellationHandler {
            do {
                let input = Pipe()
                let output = Pipe()
                process.executableURL = Bundle.main.executableURL
                process.arguments = ["--extension-worker"]
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                let data = try JSONEncoder().encode(request)
                try Task.checkCancellation()
                try process.run()
                if Task.isCancelled { process.terminate() }
                let writer = input.fileHandleForWriting
                _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                do {
                    try writer.write(contentsOf: data)
                    try writer.close()
                } catch {
                    try? writer.close()
                    throw error
                }
                let result = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGALRM {
                    return ExtensionReply(error: "Script timed out after 8 seconds.")
                }
                guard process.terminationStatus == 0 else { return ExtensionReply(error: "Script worker stopped unexpectedly.") }
                return try JSONDecoder().decode(ExtensionReply.self, from: result)
            } catch {
                return ExtensionReply(error: error.localizedDescription)
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private struct ScriptFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class ScriptBridge {
    let request: ExtensionRequest
    var reply: ExtensionReply

    init(_ request: ExtensionRequest) {
        self.request = request
        reply = ExtensionReply(storage: request.storage)
    }

    func evaluate() -> ExtensionReply {
        do {
            guard let context = JSContext() else { throw ScriptFailure("JavaScriptCore unavailable") }
            let invoke: @convention(block) (String, String) -> String = { [self] name, args in
                do {
                    let arguments = try JSONDecoder().decode([String].self, from: Data(args.utf8))
                    let value = try call(name, arguments)
                    return Self.json(["value": value])
                } catch {
                    return Self.json(["error": error.localizedDescription])
                }
            }
            let factory = context.evaluateScript(try ExtensionResources.read("runtime.js"))
            let runtime = factory?.call(withArguments: [invoke, request.settings, request.action])
            context.evaluateScript(request.source, withSourceURL: URL(string: "file:///extension.js"))
            if let exception = context.exception {
                throw ScriptFailure("\(exception.toString() ?? "Script error") at line \(exception.forProperty("line")?.toInt32() ?? 0)")
            }
            runtime?.invokeMethod("run", withArguments: [])
            guard let value = runtime?.invokeMethod("result", withArguments: []), value.isString,
                  let data = value.toString()?.data(using: .utf8) else {
                throw ScriptFailure("Unresolved promise. Use the built-in Taskbar APIs.")
            }
            guard data.count <= 128 * 1024 else { throw ScriptFailure("Output exceeds 128 KB") }
            let decoder = JSONDecoder()
            if request.action == "inspect" {
                let result = try decoder.decode(Result<ExtensionManifest>.self, from: data)
                reply.manifest = result.value
                reply.error = result.error
            } else {
                let result = try decoder.decode(Result<ExtensionItem>.self, from: data)
                reply.item = result.value
                reply.error = result.error
            }
        } catch {
            reply.error = error.localizedDescription
        }
        return reply
    }

    private struct Result<Value: Decodable>: Decodable {
        let value: Value?
        let error: String?
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return #"{"error":"Invalid result"}"# }
        return String(decoding: data, as: UTF8.self)
    }

    private func call(_ name: String, _ args: [String]) throws -> Any {
        let key = args.first ?? ""
        if name == "log" {
            if reply.log.count < 20 { reply.log.append(String(key.prefix(512))) }
            return NSNull()
        }
        guard request.action != "inspect" else { throw ScriptFailure("Use APIs only in render or action handlers.") }
        switch name {
        case "codex", "claude":
            reply.observed.insert("usage:\(name)")
            let windows = name == "claude" ? request.claude?.current : nil
            guard let usage = name == "codex" ? request.codex : windows?.first, usage.isCurrent else { return NSNull() }
            var value: [String: Any] = ["percent": usage.percent, "minutes": usage.minutes, "detail": usage.detail]
            if let windows {
                value["detail"] = ClaudeUsage.Snapshot.detail(windows)
                value["stale"] = ClaudeUsage.Snapshot.stale(usage)
            }
            value["resetsAt"] = usage.resetsAt
            return value
        case "get", "set":
            reply.observed.insert("storage")
            if name == "set" {
                guard args.count == 2 else { throw ScriptFailure("Expected two strings for storage.set") }
                var candidate = reply.storage
                candidate[key] = args[1]
                guard try JSONEncoder().encode(candidate).count <= 16384 else {
                    throw ScriptFailure("Storage exceeds 16 KB")
                }
                reply.storage = candidate
            }
            return reply.storage[key] as Any? ?? NSNull()
        case "battery":
            reply.observed.insert("system:battery")
            guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return NSNull() }
            for source in sources {
                guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      let current = values[kIOPSCurrentCapacityKey] as? Int,
                      let max = values[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                return ["percent": current * 100 / max, "charging": values[kIOPSIsChargingKey] as? Bool ?? false] as [String: Any]
            }
            return NSNull()
        case "fetch", "open":
            guard let url = URL(string: key), url.scheme == "https", let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { throw ScriptFailure("Expected an HTTPS URL") }
            if name == "fetch" {
                reply.observed.insert("network:\(host.lowercased())")
                return try ExtensionHTTP.fetch(url)
            }
            reply.observed.insert("open:\(host.lowercased())")
            try open(url)
            return NSNull()
        case "settings":
            guard key == "battery" else { throw ScriptFailure("Unknown settings pane") }
            reply.observed.insert("settings:battery")
            try open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
            return NSNull()
        default:
            throw ScriptFailure("Unknown Taskbar API")
        }
    }

    private func open(_ url: URL) throws {
        guard request.action == "click" || request.action.hasPrefix("menu:") else {
            throw ScriptFailure("Open links or settings only from a click or menu action")
        }
        reply.openURL = url
    }
}

private final class ExtensionHTTP: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func fetch(_ url: URL) throws -> Any {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Data?>(nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: ExtensionHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: url) { file, response, _ in
            defer { done.signal() }
            guard let file, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: file) else { return }
            result.withLock { $0 = data }
        }.resume()
        guard done.wait(timeout: .now() + 6) == .success, let data = result.withLock({ $0 }) else {
            throw ScriptFailure("HTTPS request failed, timed out or exceeded 1 MB")
        }
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }
}
