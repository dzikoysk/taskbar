import Foundation
import AppKit

extension ScriptBridge {
    var isInteraction: Bool {
        request.action == "click" || request.action.hasPrefix("menu:") || request.action.hasPrefix("ui:")
    }

    private func require(_ permission: String) throws {
        guard request.grants.contains(permission) else { throw ScriptFailure("Access denied: \(permission)") }
        reply.observed.insert(permission)
    }

    private func command(_ name: String, _ args: [String]) throws -> Any {
        guard isInteraction else { throw ScriptFailure("This action requires a user click") }
        reply.commands.append([name] + args)
        return NSNull()
    }

    func systemCall(_ name: String, _ args: [String]) throws -> Any {
        let key = args.first ?? ""
        let value = args.dropFirst().first ?? ""
        switch name {
        case "hook":
            if request.action == "hook" {
                guard key.utf8.count <= 16384 else { throw ScriptFailure("Hook sample exceeds 16 KB") }
                reply.hookData = key
                return NSNull()
            }
            guard !request.id.isEmpty else { return NSNull() }
            let url = ExtensionHook.url(request.id)
            reply.watches.insert(url)
            return (try? ExtensionSystem.read(url)) as Any? ?? NSNull()
        case "state":
            if args.count == 2 { reply.state[key] = value }
            return reply.state[key] as Any? ?? NSNull()
        case "secret":
            try require("secret:" + key)
            return request.secrets[key] as Any? ?? NSNull()
        case "stats":
            try require("system:stats")
            return ExtensionSystem.stats()
        case "watch", "read", "list", "newFile", "newFolder", "openFile", "reveal":
            let create = name == "newFile" || name == "newFolder"
            let (url, permission) = try ExtensionAccess(grants: request.grants).file(key, write: create)
            reply.observed.insert(permission)
            switch name {
            case "watch":
                reply.watches.insert(url)
                return NSNull()
            case "read": return try ExtensionSystem.read(url)
            case "list": return try ExtensionSystem.list(url, hidden: value == "true")
            case "openFile", "reveal": return try command(name, [url.path])
            default:
                guard isInteraction, !value.isEmpty, value != ".", value != "..", !value.utf8.contains(47),
                      !value.utf8.contains(0) else { throw ScriptFailure("Create from an action with a file name") }
                let destination = url.appendingPathComponent(value, isDirectory: name == "newFolder")
                if name == "newFolder" {
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
                } else {
                    try Data().write(to: destination, options: .withoutOverwriting)
                }
                return destination.path
            }
        case "spawn":
            try require("process:" + key)
            let child = try ExtensionProcess(key, arguments: Array(args.dropFirst()), timeout: remaining)
            let id = UUID().uuidString
            children[id] = child
            return id
        case "write", "readLine", "finish", "terminate":
            guard let child = children[key] else { throw ScriptFailure("Invalid process handle") }
            if name == "write" { try child.write(value) }
            else if name == "readLine" { return try child.line() as Any? ?? NSNull() }
            else {
                children[key] = nil
                defer { child.close() }
                if name == "finish" { return try child.finish() }
            }
            return NSNull()
        case "audio":
            try require("audio:read")
            return MixerDevice.connected().map { device -> [String: Any] in
                ["id": device.uid, "name": device.name, "side": device.side.rawValue.lowercased(),
                 "current": device.side.current == device.object]
            }
        case "calendar":
            try require("calendar:read")
            return try ExtensionSystem.calendar(args)
        case "clipboard":
            try require("clipboard:read")
            return NSPasteboard.general.string(forType: .string) as Any? ?? NSNull()
        case "closePanel": return try command(name, [""])
        case "copy":
            try require("clipboard:write")
            return try command(name, [key])
        case "showTerminal":
            try require("files:context")
            guard request.filesAction == true, request.browser != nil else {
                throw ScriptFailure("Show the terminal from a Files action.")
            }
            return try command(name, [""])
        case "browser":
            try require("files:context")
            return String(decoding: try JSONEncoder().encode(request.browser), as: UTF8.self)
        case "windows":
            try require("windows:read")
            return request.windows
        case "activate":
            try require("windows:activate")
            return try command(name, [key])
        case "apps":
            try require("apps:read")
            return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map {
                ["name": $0.localizedName ?? "", "id": $0.bundleIdentifier ?? ""]
            }
        case "launch":
            try require("apps:launch")
            return try command(name, [key])
        case "event":
            try require("events:" + key)
            reply.events.insert(key)
            return NSNull()
        case "notify":
            try require("notifications")
            reply.commands.append([name, key, value])
            return NSNull()
        default: throw ScriptFailure("Unknown Taskbar API")
        }
    }
}
