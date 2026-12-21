import Foundation
import UniformTypeIdentifiers

enum FileContent {
    case text(String, truncated: Bool)
    case quickLook
    case unavailable

    static let limit = 256 * 1024

    @concurrent static func load(_ url: URL) async -> Self {
        guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
              info.isRegularFile == true else { return .unavailable }
        if let type = info.contentType, [UTType.image, .pdf, .movie, .audio, .rtf].contains(where: { type.conforms(to: $0) }) {
            return .quickLook
        }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            if bytes.contains(0) { return .quickLook }
            let truncated = bytes.count > limit
            if !truncated && String(data: bytes, encoding: .utf8) == nil { return .quickLook }
            return .text(String(decoding: bytes.prefix(limit), as: UTF8.self), truncated: truncated)
        } catch { return .unavailable }
    }
}
