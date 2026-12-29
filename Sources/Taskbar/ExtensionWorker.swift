import Foundation
import Synchronization
import IOKit.ps
import JavaScriptCore
import AppKit

struct ExtensionManifest: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let author: String
    var permissions: [String]
    var oauth: OAuthProvider?
    let seconds: Int
    let icon: String
    let clickable: Bool
    var mediaTarget: MediaTarget?
    var fields: [String: ExtensionField] = [:]
    var playerFields: [String] = []

    var regularFields: [String] { fields.keys.filter { !playerFields.contains($0) }.sorted() }

    func playerValue(_ key: String, settings: [String: String]) -> Bool {
        (settings[key] ?? fields[key]?.fallback) == "true"
    }

    func allowsSecret(_ secret: String, settings: [String: String]) -> Bool {
        playerFields.allSatisfy { fields[$0]?.gatesSecret != secret || playerValue($0, settings: settings) }
    }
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
    var media: ProviderTrack?
    var files: BrowserTools?
    var panel: ExtensionNode?
    var style: ExtensionStyle?
    var inline: [ExtensionNode]?
    var published: String?
    var refreshAt: Double?
}

struct ExtensionRequest: Codable, Sendable {
    let source: String
    let action: String
    var settings: [String: String] = [:]
    var storage: [String: String] = [:]
    var id = ""
    var grants: Set<String> = []
    var secrets: [String: String] = [:]
    var oauth: OAuthAccess?
    var published: [String: String] = [:]
    var state: [String: String] = [:]
    var payload = ""
    var browser: BrowserContext?
    var filesAction: Bool?
    var windows: String = "[]"
    var visible = false
    var deadline: UInt32 { grants.contains(where: { $0.hasPrefix("process:") }) ? 20 : 8 }
}

struct ExtensionReply: Codable, Sendable {
    var manifest: ExtensionManifest?
    var item: ExtensionItem?
    var error: String?
    var log: [String] = []
    var observed: Set<String> = []
    var storage: [String: String] = [:]
    var openURL: URL?
    var state: [String: String] = [:]
    var watches: Set<URL> = []
    var events: Set<String> = []
    var commands: [[String]] = []
    var hookOutput: String?
    var hookData: String?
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

    static func source(_ file: URL, id: String, dependency: (URL) -> Void = { _ in }) throws -> String {
        func part(_ url: URL) throws -> String {
            let fields = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard fields.isRegularFile == true, fields.isSymbolicLink == false,
                  (fields.fileSize ?? Int.max) <= 131072 else { throw ScriptFailure("Use regular files up to 128 KB") }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let entry = try part(file)
        let root = file.deletingLastPathComponent()
        let manifest = root.appending(component: "manifest.json")
        guard id.hasSuffix(".taskbar/index.js"), FileManager.default.fileExists(atPath: manifest.path) else { return entry }
        dependency(manifest)
        struct Project: Decodable { let scripts: [String] }
        let project = try JSONDecoder().decode(Project.self, from: Data(try part(manifest).utf8))
        var prefix = ""
        for name in project.scripts {
            guard !name.utf8.contains(47), !name.utf8.contains(0), name.hasSuffix(".js"), name != "index.js"
            else { throw ScriptFailure("Use sibling .js files in manifest.json") }
            let helper = root.appending(component: name)
            dependency(helper)
            prefix += try part(helper) + "\n;\n"
            guard prefix.utf8.count + entry.utf8.count <= 131072 else { throw ScriptFailure("Scripts exceed 128 KB") }
        }
        return prefix + entry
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
            // The worker can be inside an infinite JS loop when stopped. Clean
            // up subprocesses on a separate queue before ending the worker.
            let watchdog = DispatchSource.makeTimerSource(queue: .global())
            signal(SIGUSR1, SIG_IGN)
            let cancellation = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .global())
            cancellation.setEventHandler { ExtensionProcess.stopAll(); _exit(125) }
            watchdog.setEventHandler { ExtensionProcess.stopAll(); _exit(124) }
            cancellation.resume()
            watchdog.schedule(deadline: .now() + Double(request.deadline))
            watchdog.resume()
            alarm(0)
            defer { cancellation.cancel(); watchdog.cancel() }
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

    // A worker can block on pipes for its entire deadline. Keep those waits off
    // Swift's cooperative executor, including for bursts of user and Files events.
    static let concurrency = 4
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "io.taskbar.extension-workers"
        queue.maxConcurrentOperationCount = concurrency
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func run(_ request: ExtensionRequest) async -> ExtensionReply {
        let process = Process()
        let cancelled = Mutex(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                workers.addOperation {
                    continuation.resume(returning: execute(request, process: process) {
                        cancelled.withLock { $0 }
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if process.isRunning { kill(process.processIdentifier, SIGUSR1) }
        }
    }

    private static func execute(_ request: ExtensionRequest, process: Process, cancelled: () -> Bool) -> ExtensionReply {
        do {
            let input = Pipe()
            let output = Pipe()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--extension-worker"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let data = try JSONEncoder().encode(request)
            guard !cancelled() else { return ExtensionReply() }
            try process.run()
            if cancelled() && process.isRunning { kill(process.processIdentifier, SIGUSR1) }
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
            if process.terminationStatus == 124 || (process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGALRM) {
                return ExtensionReply(error: "Script timed out after \(request.deadline) seconds.")
            }
            guard process.terminationStatus == 0 else { return ExtensionReply(error: "Script worker stopped unexpectedly.") }
            return try JSONDecoder().decode(ExtensionReply.self, from: result)
        } catch {
            return ExtensionReply(error: error.localizedDescription)
        }
    }
}

struct ScriptFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class ScriptBridge {
    let request: ExtensionRequest
    var reply: ExtensionReply
    var children: [String: ExtensionProcess] = [:]
    private let started = ProcessInfo.processInfo.systemUptime
    var remaining: TimeInterval { max(0, Double(request.deadline) - (ProcessInfo.processInfo.systemUptime - started) - 1) }

    init(_ request: ExtensionRequest) {
        self.request = request
        reply = ExtensionReply(storage: request.storage, state: request.state)
    }

    func evaluate() -> ExtensionReply {
        defer { children.values.forEach { $0.close() } }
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
            let runtime = factory?.call(withArguments: [invoke, request.settings, request.action, request.payload, request.visible])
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
                if let target = result.value?.mediaTarget {
                    let grants = Set(result.value?.permissions ?? [])
                    if let host = target.artworkHost, !grants.contains("media:artwork:" + host) {
                        throw ScriptFailure("Declare media:artwork:<host> for desktop artwork.")
                    }
                    guard target.code != nil, !target.bundleID.isEmpty,
                          !target.bundleID.contains(":"), !target.bundleID.utf8.contains(0),
                          grants.contains("media:provide"), grants.contains(target.permission) else {
                        throw ScriptFailure("Invalid media target or missing playback permission.")
                    }
                }
                var manifest = result.value
                if let provider = manifest?.oauth {
                    try provider.validate(fields: manifest?.fields ?? [:])
                    manifest?.permissions.append(provider.permission)
                    manifest?.permissions.append("network:" + provider.apiHost)
                }
                reply.manifest = manifest
                reply.error = result.error
            } else if request.action == "hook" {
                let result = try decoder.decode(Result<String>.self, from: data)
                reply.hookOutput = result.value
                reply.error = result.error
            } else {
                let result = try decoder.decode(Result<ExtensionItem>.self, from: data)
                if let track = result.value?.media {
                    guard request.grants.contains("media:provide") else { throw ScriptFailure("Access denied: media:provide") }
                    guard (track.title?.count ?? 0) <= 256, (track.artist?.count ?? 0) <= 256 else {
                        throw ScriptFailure("Media fields are limited to 256 characters.")
                    }
                    let buttons = track.buttons ?? []
                    guard buttons.count <= 4, Set(buttons.map(\.id)).count == buttons.count,
                          buttons.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 128 &&
                              !$0.label.isEmpty && $0.label.count <= 128 && !$0.icon.isEmpty && $0.icon.count <= 80 }) else {
                        throw ScriptFailure("Use up to four media buttons with unique IDs, icons and labels.")
                    }
                    if track.artwork != nil {
                        guard let host = track.artworkURL?.host?.lowercased(),
                              request.grants.contains("media:artwork:" + host) else {
                            throw ScriptFailure("Use HTTPS artwork and declare media:artwork:<host>.")
                        }
                        reply.observed.insert("media:artwork:" + host)
                    }
                    reply.observed.insert("media:provide")
                }
                if let tools = result.value?.files {
                    guard request.grants.contains("files:context") else { throw ScriptFailure("Access denied: files:context") }
                    let actions = (tools.menu ?? []) + tools.buttons
                    guard Set(actions.map(\.id)).count == actions.count,
                          actions.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }),
                          (tools.menu?.count ?? 0) <= 16 else {
                        throw ScriptFailure("Check Files action IDs, titles and menu length.")
                    }
                }
                try result.value?.panel?.validate()
                try result.value?.inline?.forEach { try $0.validate() }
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
        case "published", "usage":
            reply.observed.insert(name + ":" + key)
            return request.published[key] as Any? ?? NSNull()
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
        case "oauthStatus":
            guard let access = request.oauth else { return NSNull() }
            return ["scopes": access.scopes, "available": access.token != nil] as [String: Any]
        case "http", "oauth", "open":
            guard let url = URL(string: key), url.scheme == "https", let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { throw ScriptFailure("Expected an HTTPS URL") }
            if name != "open" {
                reply.observed.insert("network:\(host.lowercased())")
                guard args.count == 2 else { throw ScriptFailure("Missing HTTP options") }
                var options = try JSONDecoder().decode(ExtensionHTTPOptions.self, from: Data(args[1].utf8))
                if name == "oauth" {
                    guard let access = request.oauth else { throw ScriptFailure("Connect in Extensions first.") }
                    try require("oauth:" + access.host)
                    try access.authorize(url, options: &options)
                }
                let response = try ExtensionHTTP.fetch(url, options: options)
                return ["status": response.status, "headers": response.headers,
                        "body": String(decoding: response.data, as: UTF8.self)] as [String: Any]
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
            return try systemCall(name, args)
        }
    }

    private func open(_ url: URL) throws {
        guard isInteraction else {
            throw ScriptFailure("Open links or settings only from a click or menu action")
        }
        reply.openURL = url
    }
}
