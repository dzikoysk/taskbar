import Foundation
import Security
import Synchronization

struct ExtensionField: Codable, Equatable, Sendable {
    let type: String
    let label: String
    let fallback: String?
    let options: [String]?
    let min: Double?
    let max: Double?
    var help: String?
    var enabledBy: String?
    var gatesSecret: String?
}

struct ExtensionNode: Codable, Equatable, Sendable {
    let type: String
    var text: String?
    var icon: String?
    var color: String?
    var size: Double?
    var weight: String?
    var template: Bool?
    var action: String?
    var value: Double?
    var values: [Double]?
    var path: String?
    var children: [ExtensionNode]?
    var spacing: Double?
    var width: Double?
    var height: Double?
    var columns: Int?
    var placeholder: String?
    var menu: [ExtensionItem.MenuItem]?

    func validate(depth: Int = 0) throws {
        guard depth < 24 else { throw ScriptFailure("Panel layout is nested too deeply") }
        for child in children ?? [] { try child.validate(depth: depth + 1) }
    }
}

struct ExtensionStyle: Codable, Equatable, Sendable {
    var size: Double?
    var weight: String?
    var spacing: Double?
    var iconSize: Double?
    var opacity: Double?
    var template: Bool?
}

enum ExtensionSecrets {
    #if TASKBAR_EXTENSION_CHECK || TASKBAR_DESKTOP_CHECK
    private static let servicePrefix = "io.taskbar.test." + UUID().uuidString + "."
    #else
    private static let servicePrefix = "io.taskbar.extension."
    #endif

    private static func query(_ id: String, _ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: servicePrefix + id,
         kSecAttrAccount as String: key]
    }

    static func read(_ id: String, _ key: String) throws -> String? {
        var query = query(id, key)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw ScriptFailure("Cannot read Keychain entry (\(status))") }
        return String(data: bytes, encoding: .utf8)
    }

    @concurrent static func write(_ value: String, id: String, key: String) async throws {
        try store(value, id: id, key: key)
    }

    static func store(_ value: String, id: String, key: String) throws {
        var query = query(id, key)
        let status: OSStatus
        if value.isEmpty {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let attributes = [kSecValueData as String: Data(value.utf8)]
            let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if update == errSecItemNotFound {
                query.merge(attributes) { _, value in value }
                status = SecItemAdd(query as CFDictionary, nil)
            } else { status = update }
        }
        guard status == errSecSuccess else { throw ScriptFailure("Cannot save Keychain entry (\(status))") }
    }
}

struct ExtensionHTTPOptions: Decodable {
    var method: String?
    var headers: [String: String]?
    var body: String?
    var timeout: Double?
}

struct ExtensionResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let data: Data
}

final class ExtensionHTTP: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.performDefaultHandling, nil)
    }

    static func request(_ url: URL, options: ExtensionHTTPOptions) throws -> URLRequest {
        let method = options.method?.uppercased() ?? "GET"
        guard ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) else { throw ScriptFailure("Invalid HTTP method") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in options.headers ?? [:] {
            guard !key.isEmpty, key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,95].contains($0) }),
                  !["host","content-length","transfer-encoding","connection","proxy-authorization"].contains(key.lowercased()),
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw ScriptFailure("Invalid or reserved HTTP header")
            }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let body = options.body {
            guard method != "GET", body.utf8.count <= 1_048_576 else { throw ScriptFailure("Invalid HTTP body") }
            request.httpBody = Data(body.utf8)
        }
        return request
    }

    static func fetch(_ url: URL, options: ExtensionHTTPOptions) throws -> ExtensionResponse {
        let request = try request(url, options: options)
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<ExtensionResponse?>(nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = min(6, max(0.1, options.timeout ?? 5))
        let session = URLSession(configuration: configuration, delegate: ExtensionHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: request) { file, response, _ in
            defer { done.signal() }
            guard let file, let http = response as? HTTPURLResponse,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: file) else { return }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { headers, pair in
                headers[String(describing: pair.key).lowercased()] = String(describing: pair.value)
            }
            result.withLock { $0 = ExtensionResponse(status: http.statusCode, headers: headers, data: data) }
        }.resume()
        guard done.wait(timeout: .now() + configuration.timeoutIntervalForResource + 0.5) == .success,
              let value = result.withLock({ $0 }) else {
            throw ScriptFailure("HTTPS request failed, timed out or exceeded 1 MB")
        }
        return value
    }
}
