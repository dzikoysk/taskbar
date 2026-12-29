import CryptoKit
import Foundation

struct OAuthProvider: Codable, Equatable, Sendable {
    let authorizationURL: URL
    let tokenURL: URL
    let apiHost: String
    let scopes: [String]
    var clientID: String?
    var dashboardURL: URL?
    var instructions: String?
    var enabledBy: String?
    var preserveState: [String]?

    func validate(fields: [String: ExtensionField]) throws {
        for url in [authorizationURL, tokenURL, dashboardURL].compactMap({ $0 }) {
            guard url.scheme == "https", url.host?.isEmpty == false, url.user == nil,
                  url.password == nil, url.fragment == nil, url.query == nil else {
                throw ScriptFailure("OAuth endpoints must be HTTPS URLs without credentials, queries or fragments.")
            }
        }
        guard apiHost.range(of: #"^[a-z0-9][a-z0-9.-]*[a-z0-9]$"#, options: .regularExpression) != nil,
              clientID?.isEmpty != true,
              scopes.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) && $0 != 34 && $0 != 92 } }),
              enabledBy.map({ fields[$0]?.type == "boolean" }) ?? true else {
            throw ScriptFailure("Invalid OAuth host, client ID, scopes or enabling setting.")
        }
    }

    var permission: String { "oauth:" + apiHost }
}

struct OAuthAccount: Sendable {
    let id: String
    let provider: OAuthProvider

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // Only the original bundled integration may reuse the pre-extension Keychain entry.
    var legacySpotify: Bool {
        id == "builtin.spotify" && provider.apiHost == "api.spotify.com" &&
        provider.authorizationURL.absoluteString == "https://accounts.spotify.com/authorize" &&
        provider.tokenURL.absoluteString == "https://accounts.spotify.com/api/token" &&
        provider.clientID == nil && Set(provider.scopes) == ["user-library-modify", "user-library-read"]
    }

    var service: String {
        if legacySpotify { return "spotify.oauth" }
        let parts = [id, provider.authorizationURL.absoluteString, provider.tokenURL.absoluteString,
                     provider.apiHost, provider.clientID ?? ""] + provider.scopes.sorted()
        return "oauth." + digest(parts.map { "\($0.utf8.count):" + $0 }.joined())
    }

    var scheme: String { legacySpotify ? "io.taskbar.spotify" : "io.taskbar.oauth." + digest(id).prefix(24) }
    var redirect: String { scheme + "://callback" }
}

struct OAuthAuthorization {
    let account: OAuthAccount
    let clientID: String
    let state = UUID().uuidString
    let verifier = base64URL((0..<32).map { _ in UInt8.random(in: .min ... .max) })

    private static func base64URL(_ bytes: some Sequence<UInt8>) -> String {
        Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    var url: URL {
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: account.redirect),
            .init(name: "state", value: state),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.base64URL(SHA256.hash(data: Data(verifier.utf8))))
        ]
        if !account.provider.scopes.isEmpty {
            items.append(.init(name: "scope", value: account.provider.scopes.joined(separator: " ")))
        }
        var parts = URLComponents(url: account.provider.authorizationURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = items
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    func exchange(_ callback: URL) throws -> [String: String] {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == account.scheme, parts.percentEncodedHost?.lowercased() == "callback",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" else {
            throw ScriptFailure("Unexpected OAuth redirect. Check the registered redirect URI.")
        }
        guard parts.fragment?.isEmpty != false else {
            throw ScriptFailure("Unexpected data after # in the OAuth redirect. Try signing in again.")
        }
        func values(_ name: String) -> [String?] {
            (parts.queryItems ?? []).filter { $0.name == name }.map(\.value)
        }
        guard values("state") == [state] else {
            throw ScriptFailure("The provider returned a missing or mismatched sign-in state. Start a new sign-in.")
        }
        let codes = values("code")
        guard values("error").isEmpty, codes.count == 1, let code = codes[0], !code.isEmpty else {
            throw ScriptFailure("Access was not granted.")
        }
        return ["grant_type": "authorization_code", "code": code, "redirect_uri": account.redirect,
                "client_id": clientID, "code_verifier": verifier]
    }

    struct Credentials: Codable {
        let clientID: String
        let access: String
        let refresh: String
        let expires: Date
        var canRead: Bool?
        var scopes: [String]?

        func granted(for account: OAuthAccount) -> [String] {
            if let scopes { return scopes }
            if account.legacySpotify && canRead != true { return ["user-library-modify"] }
            return account.provider.scopes
        }

        var renewal: [String: String] {
            ["grant_type": "refresh_token", "client_id": clientID, "refresh_token": refresh]
        }

        init(account: OAuthAccount, clientID: String, data: Data, previous: Credentials? = nil) throws {
            struct Reply: Decodable {
                let access_token: String
                let refresh_token: String?
                let expires_in: Int
                let scope: String?
                let token_type: String?
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  let refresh = reply.refresh_token ?? previous?.refresh, !refresh.isEmpty,
                  !reply.access_token.isEmpty, reply.expires_in > 0,
                  (reply.token_type ?? "Bearer").lowercased() == "bearer" else {
                throw ScriptFailure("The provider returned incomplete credentials. Please reconnect.")
            }
            let granted = reply.scope?.split(separator: " ").map(String.init)
                ?? previous?.granted(for: account) ?? account.provider.scopes
            guard Set(granted).isSubset(of: account.provider.scopes),
                  account.provider.scopes.isEmpty || !granted.isEmpty else {
                throw ScriptFailure("Unexpected OAuth scopes. Please reconnect.")
            }
            scopes = granted
            self.clientID = clientID
            self.access = reply.access_token
            self.refresh = refresh
            self.expires = Date().addingTimeInterval(TimeInterval(reply.expires_in))
        }
    }

    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return fields.map { key, value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }
            .joined(separator: "&")
    }
}

struct OAuthAccess: Codable, Sendable {
    let host: String
    let scopes: [String]
    let token: String?

    func authorize(_ url: URL, options: inout ExtensionHTTPOptions) throws {
        guard url.scheme == "https", url.host?.lowercased() == host, url.port == nil || url.port == 443,
              url.user == nil, url.password == nil, url.fragment == nil,
              options.headers?.keys.contains(where: { $0.lowercased() == "authorization" }) != true else {
            throw ScriptFailure("Use the declared OAuth API host without an Authorization header.")
        }
        guard let token else { throw ScriptFailure("Could not refresh access. Reconnect in Extensions.") }
        var headers = options.headers ?? [:]
        headers["Authorization"] = "Bearer " + token
        options.headers = headers
    }
}

// Serialize refresh and disconnect so a late refresh cannot restore a removed account.
actor OAuthAccounts {
    // Keychain and the token exchange are synchronous. Never occupy a cooperative worker while waiting.
    private let queue = DispatchSerialQueue(label: "io.taskbar.oauth", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let shared = OAuthAccounts()
    struct Connection {
        let clientID: String?
        let scopes: [String]
    }
    private typealias Credentials = OAuthAuthorization.Credentials
    private var connections: [String: Connection?] = [:]
    private let fetch: @Sendable (URL, ExtensionHTTPOptions) throws -> ExtensionResponse

    init(fetch: @escaping @Sendable (URL, ExtensionHTTPOptions) throws -> ExtensionResponse = ExtensionHTTP.fetch) {
        self.fetch = fetch
    }

    private func credentials(_ account: OAuthAccount) throws -> Credentials? {
        guard let value = try ExtensionSecrets.read(account.service, "account") else { return nil }
        return try JSONDecoder().decode(Credentials.self, from: Data(value.utf8))
    }

    private func request(_ account: OAuthAccount, fields: [String: String], clientID: String,
                         previous: Credentials? = nil) throws -> Credentials {
        let options = ExtensionHTTPOptions(method: "POST", headers: ["Content-Type": "application/x-www-form-urlencoded"],
                                           body: OAuthAuthorization.form(fields))
        let response = try fetch(account.provider.tokenURL, options)
        guard response.status == 200 else {
            throw ScriptFailure("Sign-in failed (\(response.status)). Check the Client ID and redirect URI.")
        }
        let result = try Credentials(account: account, clientID: clientID, data: response.data, previous: previous)
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        try ExtensionSecrets.store(json, id: account.service, key: "account")
        connections[account.service] = Connection(clientID: clientID, scopes: result.granted(for: account))
        return result
    }

    func connect(_ login: OAuthAuthorization, callback: URL) throws {
        _ = try request(login.account, fields: login.exchange(callback), clientID: login.clientID)
    }

    func disconnect(_ account: OAuthAccount) throws {
        if account.legacySpotify { try ExtensionSecrets.store("", id: account.id, key: "token") }
        try ExtensionSecrets.store("", id: account.service, key: "account")
        connections[account.service] = .some(nil)
    }

    func status(_ account: OAuthAccount) throws -> Connection? {
        if let cached = connections[account.service] { return cached }
        let connection: Connection?
        if let stored = try credentials(account) {
            connection = Connection(clientID: stored.clientID, scopes: stored.granted(for: account))
        } else if account.legacySpotify, try ExtensionSecrets.read(account.id, "token") != nil {
            connection = Connection(clientID: nil, scopes: ["user-library-modify"])
        } else {
            connection = nil
        }
        connections[account.service] = .some(connection)
        return connection
    }

    func access(_ account: OAuthAccount, includeToken: Bool) -> OAuthAccess? {
        guard let connection = try? status(account) else { return nil }
        let token = includeToken ? try? token(account) : nil
        let scopes = (try? status(account))?.scopes ?? connection.scopes
        return OAuthAccess(host: account.provider.apiHost, scopes: scopes, token: token)
    }

    private func token(_ account: OAuthAccount) throws -> String? {
        guard let stored = try credentials(account) else {
            return account.legacySpotify ? try ExtensionSecrets.read(account.id, "token") : nil
        }
        if stored.expires.timeIntervalSinceNow > 60 { return stored.access }
        return try request(account, fields: stored.renewal, clientID: stored.clientID, previous: stored).access
    }
}
