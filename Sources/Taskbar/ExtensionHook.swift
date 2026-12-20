import Foundation

enum ExtensionHook {
    static func url(_ id: String) -> URL {
        let key = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return URL.applicationSupportDirectory.appending(path: "Taskbar/Hooks/\(key).json")
    }

    static func run(_ id: String) {
        do {
            let file: URL
            if id.hasPrefix("builtin."), !id.contains("/") {
                file = ExtensionResources.directory.appending(component: String(id.dropFirst(8)) + ".js")
            } else {
                let name = String(id.dropFirst(6))
                let parts = name.split(separator: "/", omittingEmptySubsequences: false)
                guard id.hasPrefix("local."), !name.hasPrefix("."),
                      (parts.count == 1 && name.hasSuffix(".js")) ||
                      (parts.count == 2 && parts[0].hasSuffix(".taskbar") && parts[1] == "index.js"),
                      UserDefaults.standard.bool(forKey: "extension.enabled." + id) else {
                    throw ScriptFailure("Unknown or disabled extension")
                }
                file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/taskbar/extensions/" + name)
            }
            var input = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
                guard input.count + chunk.count <= 1048576 else { throw ScriptFailure("Hook input exceeds 1 MB") }
                input.append(chunk)
            }
            let source = try ExtensionResources.source(file, id: id)
            alarm(8)
            let result = ScriptBridge(ExtensionRequest(source: source, action: "hook", id: id,
                payload: String(decoding: input, as: UTF8.self))).evaluate()
            if let error = result.error { throw ScriptFailure(error) }
            if let sample = result.hookData {
                let destination = url(id)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try Data(sample.utf8).write(to: destination, options: .atomic)
            }
            if let text = result.hookOutput, !text.isEmpty { print(text) }
        } catch {
            FileHandle.standardError.write(Data("Taskbar could not process the extension hook.\n".utf8))
        }
    }
}
