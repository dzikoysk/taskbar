import CryptoKit
import Foundation

struct SpotifyAuthorization {
    static let scheme = "io.taskbar.spotify"
    private static let host = "callback"
    static let redirect = scheme + "://" + host
    static let scope = "user-library-modify user-library-read"
    let clientID: String
    let state = UUID().uuidString
    let verifier = base64URL((0..<32).map { _ in UInt8.random(in: .min ... .max) })

    private static func base64URL(_ bytes: some Sequence<UInt8>) -> String {
        Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    var url: URL {
        URL(string: "https://accounts.spotify.com/authorize")!.appending(queryItems: [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "scope", value: Self.scope),
            .init(name: "state", value: state),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.base64URL(SHA256.hash(data: Data(verifier.utf8))))
        ])
    }

    func exchange(_ callback: URL) throws -> [String: String] {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme, parts.percentEncodedHost?.lowercased() == Self.host,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" else {
            throw ScriptFailure("Unexpected Spotify redirect. Check the redirect URI in your Spotify app settings.")
        }
        guard parts.fragment?.isEmpty != false else {
            throw ScriptFailure("Unexpected data after # in the Spotify redirect. Try signing in again.")
        }
        func values(_ name: String) -> [String?] {
            (parts.queryItems ?? []).filter { $0.name == name }.map(\.value)
        }
        guard values("state") == [state] else {
            throw ScriptFailure("Spotify returned a missing or mismatched sign-in state. Start a new sign-in.")
        }
        let codes = values("code")
        guard values("error").isEmpty, codes.count == 1, let code = codes[0], !code.isEmpty else {
            throw ScriptFailure("Spotify access was not granted.")
        }
        return ["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
                "client_id": clientID, "code_verifier": verifier]
    }

    struct Credentials: Codable {
        let clientID: String
        let access: String
        let refresh: String
        let expires: Date
        let canRead: Bool?

        var renewal: [String: String] {
            ["grant_type": "refresh_token", "client_id": clientID, "refresh_token": refresh]
        }

        init(clientID: String, data: Data, previous: Credentials? = nil) throws {
            struct Reply: Decodable {
                let access_token: String
                let refresh_token: String?
                let expires_in: Int
                let scope: String?
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  let refresh = reply.refresh_token ?? previous?.refresh, !refresh.isEmpty,
                  !reply.access_token.isEmpty, reply.expires_in > 0 else {
                throw ScriptFailure("Spotify returned incomplete credentials. Please reconnect.")
            }
            let scopes = reply.scope?.split(separator: " ")
            if let scopes, !scopes.contains("user-library-modify") {
                throw ScriptFailure("Reconnect Spotify and allow saving tracks.")
            }
            canRead = scopes?.contains("user-library-read") ?? previous?.canRead ?? (previous == nil)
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

// Serialize refresh and disconnect so a late refresh cannot restore a removed account.
actor SpotifyAccount {
    static let shared = SpotifyAccount()
    static let plugin = "builtin.spotify"
    private let service = "spotify.oauth"
    struct Connection {
        let clientID: String?
        let canRead: Bool
    }
    private var connection: Connection?
    private var loaded = false
    private typealias Credentials = SpotifyAuthorization.Credentials

    private func credentials() throws -> Credentials? {
        guard let value = try ExtensionSecrets.read(service, "account") else { return nil }
        return try JSONDecoder().decode(Credentials.self, from: Data(value.utf8))
    }

    private func request(_ fields: [String: String], clientID: String, previous: Credentials? = nil) throws -> Credentials {
        let options = ExtensionHTTPOptions(method: "POST", headers: ["Content-Type": "application/x-www-form-urlencoded"],
                                           body: SpotifyAuthorization.form(fields))
        let response = try ExtensionHTTP.fetch(URL(string: "https://accounts.spotify.com/api/token")!, options: options)
        guard response.status == 200 else {
            throw ScriptFailure("Spotify sign-in failed (\(response.status)). Check the Client ID and redirect URI.")
        }
        let result = try Credentials(clientID: clientID, data: response.data, previous: previous)
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        try ExtensionSecrets.store(json, id: service, key: "account")
        connection = Connection(clientID: clientID, canRead: result.canRead == true)
        loaded = true
        return result
    }

    func connect(_ login: SpotifyAuthorization, callback: URL) throws {
        _ = try request(login.exchange(callback), clientID: login.clientID)
    }

    func disconnect() throws {
        try ExtensionSecrets.store("", id: Self.plugin, key: "token")
        try ExtensionSecrets.store("", id: service, key: "account")
        connection = nil
        loaded = true
    }

    func status() throws -> Connection? {
        if !loaded {
            if let stored = try credentials() {
                connection = Connection(clientID: stored.clientID, canRead: stored.canRead == true)
            } else if try ExtensionSecrets.read(Self.plugin, "token") != nil {
                connection = Connection(clientID: nil, canRead: false)
            }
            loaded = true
        }
        return connection
    }

    func access(for action: String, hasTrack: Bool) -> (connected: Bool, canRead: Bool, token: String?) {
        guard let account = try? status() else { return (false, false, nil) }
        let lookup = account.canRead && ((action == "render" && hasTrack) || action.hasPrefix("ui:media:button:check:"))
        let edit = action.hasPrefix("ui:media:button:save:") || action.hasPrefix("ui:media:button:remove:")
        let access = lookup || edit ? try? token() : nil
        return (true, connection?.canRead == true, access)
    }

    private func token() throws -> String? {
        guard let stored = try credentials() else { return try ExtensionSecrets.read(Self.plugin, "token") }
        if stored.expires.timeIntervalSinceNow > 60 { return stored.access }
        return try request(stored.renewal, clientID: stored.clientID, previous: stored).access
    }
}
