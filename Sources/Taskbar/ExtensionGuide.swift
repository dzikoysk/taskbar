import Foundation

enum ExtensionGuide {
    static func text() throws -> String {
        """
        Write one plain JavaScript file for Taskbar on macOS using only the API below.
        In a Taskbar starter project (*.taskbar), read README.md and edit its index.js in place.
        Otherwise create a unique .js file under ~/.config/taskbar/extensions/ (create the folder if needed).
        Keep it under 128 KB. Do not edit the app bundle or overwrite unrelated scripts.
        Register one extension at the top level. Put data access and side effects inside callbacks.
        Declare every access in permissions. Use secret fields for Keychain values. Never log or publish secrets.
        Use taskbar.ui for native panels. Handle control IDs in onAction. Keep JSON state in taskbar.state.
        For apps with standard Prev, PlPs and Next Apple events, use taskbar.extension(taskbar.media.desktopPlayer(options)).
        See Spotify in Show Source. Verify the app's notification and event class before using the helper.
        For the shared player declare media:provide. Return {media:null} when idle. Handle media:* controls in onAction.
        Subscribe to audio:<bundle ID> for output activity or notification:<exact name> for untrusted distributed metadata.
        Declare events:<subscription> for each. Read onEvent(name, data) and keep the latest track in taskbar.state.
        For the full Files window request files:context and read taskbar.files.context() in render().
        Return {files:{}} when disconnected. Returning only files tools keeps the bar free of extra icons.
        Use unique action IDs. onAction receives the clicked path for row menus and null for toolbar or notice buttons.
        Request separate read access for contents. Files paths can be visible even while the window is in the background.
        Use taskbar.visible to defer expensive panel work. Review process grants as full account access.
        For project helpers use manifest.json with a scripts array. Keep existing projects compatible.
        Explain the requested access and how to test the result. Leave enabling it to the user.
        Tell the user how to review the code with Show Source in Taskbar Settings > Extensions,
        enable it themselves, and expand Console for logs.
        Saving edits reloads an enabled script automatically.

        API reference (TypeScript declarations for use from JavaScript)
        \(try ExtensionResources.read("taskbar.d.ts"))

        Working JavaScript example
        \(try ExtensionResources.read("starter.js"))
        """
    }

    static func config(executable: String) throws -> String {
        let server: [String: Any] = ["command": executable, "args": ["--mcp"]]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["taskbar": server]],
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func prompt(executable: String) -> String {
        let quoted = executable.replacingOccurrences(of: "'", with: "'\\''")
        return """
        Run the following command to read my installed Taskbar extension API and example:
        '\(quoted)' --extension-guide
        Follow that guide to create a Taskbar extension that ...
        """
    }
}

// One read-only tool over stdio. Never inspect the local extensions folder or start the GUI here.
enum ExtensionMCP {
    private typealias Object = [String: Any]
    private static let tool = "taskbar_extension_guide"
    private static let modern = "2026-07-28"
    private static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static func run() {
        while let line = readLine() {
            guard let reply = response(to: line),
                  var data = try? JSONSerialization.data(withJSONObject: reply) else { continue }
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }

    private static func response(to line: String) -> Object? {
        var id: Any = NSNull()
        func failure(_ code: Int, _ message: String, data: Object? = nil) -> Object {
            var error: Object = ["code": code, "message": message]
            error["data"] = data
            return ["jsonrpc": "2.0", "id": id, "error": error]
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else {
            return failure(-32700, "Parse error")
        }
        guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return failure(-32600, "Invalid Request") }
        guard let requestID = request["id"] else { return nil } // Notifications have no reply.
        guard requestID is String || (requestID is NSNumber && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID())
        else { return failure(-32600, "Invalid request ID") }
        id = requestID
        guard let params = (request["params"] ?? Object()) as? Object else { return failure(-32602, "Invalid params") }

        let version = (params["_meta"] as? Object)?["io.modelcontextprotocol/protocolVersion"] as? String
        if let version, version != modern {
            return failure(-32022, "Unsupported protocol version", data: ["supported": [modern], "requested": version])
        }
        let info = ["name": "taskbar", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]
        let instructions = "Call \(tool) before writing a JavaScript extension for Taskbar on macOS."
        var result: Object = [:]
        switch method {
        case "server/discover":
            result = ["supportedVersions": [modern], "capabilities": ["tools": Object()], "instructions": instructions]
        case "initialize":
            guard let requested = params["protocolVersion"] as? String else { return failure(-32602, "Missing protocolVersion") }
            result = ["protocolVersion": legacy.contains(requested) ? requested : legacy[0],
                      "serverInfo": info, "capabilities": ["tools": Object()], "instructions": instructions]
        case "ping":
            break
        case "tools/list":
            let definition: Object = [
                "name": tool,
                "description": "Read the installed Taskbar JavaScript API, example extension, and local setup and test steps.",
                "inputSchema": ["type": "object", "properties": Object(), "additionalProperties": false],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ]
            result["tools"] = [definition]
        case "tools/call":
            guard params["name"] as? String == tool, let args = (params["arguments"] ?? Object()) as? Object,
                  args.isEmpty else { return failure(-32602, "Expected \(tool) with no arguments") }
            let guide = try? ExtensionGuide.text()
            result = ["content": [["type": "text", "text": guide ?? "Taskbar extension resources are missing. Reinstall Taskbar."]],
                      "isError": guide == nil]
        default:
            return failure(-32601, "Method not found")
        }
        if version == modern || method == "server/discover" {
            result["resultType"] = "complete"
            result["_meta"] = ["io.modelcontextprotocol/serverInfo": info]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
