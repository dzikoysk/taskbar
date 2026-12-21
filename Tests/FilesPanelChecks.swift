import Foundation

@main
enum FilesPanelChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Files QA " + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Sample.swift")
        try Data("let text = \"🌐\"".utf8).write(to: file)
        guard case .text(let code, false) = await FileContent.load(file), code.contains("🌐") else { fatalError() }
        try Data(repeating: 65, count: FileContent.limit + 50).write(to: file)
        guard case .text(let text, true) = await FileContent.load(file), text.count == FileContent.limit else { fatalError() }
        try Data([0, 1, 2]).write(to: file)
        guard case .quickLook = await FileContent.load(file) else { fatalError() }
        print("Files: text, binary fallback and truncation passed.")
    }
}
