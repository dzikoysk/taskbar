import Foundation

enum PluginAPIChecks {
    private static func checkSpotifyLogin() throws {
        let provider = OAuthProvider(authorizationURL: URL(string: "https://accounts.spotify.com/authorize")!,
            tokenURL: URL(string: "https://accounts.spotify.com/api/token")!, apiHost: "api.spotify.com",
            scopes: ["user-library-modify", "user-library-read"])
        let account = OAuthAccount(id: "builtin.spotify", provider: provider)
        precondition(account.service == "spotify.oauth" && account.redirect == "io.taskbar.spotify://callback")
        let local = OAuthAccount(id: "local.example.js", provider: provider)
        precondition(local.service != account.service && local.scheme != account.scheme)
        let login = OAuthAuthorization(account: account, clientID: "test")
        let params = URLComponents(url: login.url, resolvingAgainstBaseURL: false)!.queryItems!
        let query = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value!) })
        precondition(query["code_challenge_method"] == "S256" && query["code_challenge"]?.count == 43)
        precondition(query["scope"] == "user-library-modify user-library-read" && !login.url.absoluteString.contains(login.verifier))
        let redirect = account.redirect
        let state = login.state
        let valid = URL(string: "\(redirect)?code=a%2Bb&state=\(state)")!
        let exchange = try login.exchange(valid)
        precondition(exchange["code_verifier"] == login.verifier && exchange["code"] == "a+b")
        precondition(OAuthAuthorization.form(exchange).contains("code=a%2Bb"))
        for response in ["\(valid.absoluteString)#", "\(redirect)/?state=\(state)&code=a%2Bb",
                         "IO.TASKBAR.SPOTIFY://CALLBACK/?code=a%2Bb&state=\(state)#"] {
            let normalized = try login.exchange(URL(string: response)!)
            precondition(normalized == exchange)
        }
        for response in ["\(valid.absoluteString)#unexpected", "\(redirect)?code=a",
                         "other://callback?code=a&state=\(state)", "\(redirect).other?code=a&state=\(state)",
                         "\(redirect):123?code=a&state=\(state)", "\(redirect)@callback?code=a&state=\(state)",
                         "\(redirect)?code=a&state=wrong", "\(redirect)?error=access_denied&state=\(state)",
                         "\(redirect)?state=\(state)&code=a&code=b", "\(redirect)/extra?state=\(state)&code=a",
                         "\(redirect)?state=\(state)&state=wrong&code=a"] {
            precondition((try? login.exchange(URL(string: response)!)) == nil)
        }
        typealias Credentials = OAuthAuthorization.Credentials
        let first = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-library-modify"}"#.utf8)
        let session = try Credentials(account: account, clientID: "test", data: first)
        precondition(session.renewal["refresh_token"] == "b" && session.expires > Date())
        let renewed = Data(#"{"access_token":"c","expires_in":3600}"#.utf8)
        let next = try Credentials(account: account, clientID: "test", data: renewed, previous: session)
        precondition(session.scopes == ["user-library-modify"] && next.scopes == session.scopes)
        let both = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-library-read user-library-modify"}"#.utf8)
        let reader = try Credentials(account: account, clientID: "test", data: both)
        let refreshed = try Credentials(account: account, clientID: "test", data: renewed, previous: reader)
        precondition(reader.scopes?.count == 2 && refreshed.scopes == reader.scopes)
        let legacy = Data(#"{"clientID":"test","access":"a","refresh":"b","expires":100}"#.utf8)
        let existing = try JSONDecoder().decode(Credentials.self, from: legacy)
        precondition(existing.granted(for: account) == ["user-library-modify"])
        precondition(next.refresh == "b" && next.access == "c")
        precondition((try? Credentials(account: account, clientID: "test", data: renewed)) == nil)
        let denied = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-read-private"}"#.utf8)
        precondition((try? Credentials(account: account, clientID: "test", data: denied)) == nil)
    }

    private static func checkOAuthProvider() async throws {
        let source = """
        taskbar.extension({
          name: "Reader",
          oauth: {
            authorizationURL: "https://login.example.org/authorize",
            tokenURL: "https://login.example.org/token",
            apiHost: "api.example.org",
            scopes: ["read"],
            clientID: "reader+desktop"
          },
          render() {
            return {text: taskbar.oauth.connected ? taskbar.oauth.scopes.join(" ") : "Offline"}
          }
        })
        """
        let inspect = await ExtensionWorker.run(.init(source: source, action: "inspect"))
        guard let manifest = inspect.manifest, let provider = manifest.oauth else { fatalError("Missing OAuth") }
        precondition(Set(manifest.permissions) == ["oauth:api.example.org", "network:api.example.org"])
        for invalid in ["http://login.example.org/token", "https://name@login.example.org/token",
                        "https://login.example.org/token?x=1", "https://login.example.org/token#fragment"] {
            let bad = source.replacingOccurrences(of: provider.tokenURL.absoluteString, with: invalid)
            let result = await ExtensionWorker.run(.init(source: bad, action: "inspect"))
            precondition(result.manifest == nil && result.error != nil)
        }
        let account = OAuthAccount(id: "local.reader.js", provider: provider)
        let login = OAuthAuthorization(account: account, clientID: provider.clientID!)
        precondition(login.url.absoluteString.contains("reader%2Bdesktop"))
        var other = provider
        other.clientID = "another"
        precondition(account.service != OAuthAccount(id: account.id, provider: other).service)
        let accounts = OAuthAccounts { endpoint, options in
            precondition(endpoint == provider.tokenURL && options.method == "POST")
            let body = options.body ?? ""
            let response: String
            if body.contains("grant_type=authorization_code") {
                precondition(body.contains("code_verifier=" + login.verifier))
                response = #"{"access_token":"initial","refresh_token":"first","expires_in":10,"scope":"read"}"#
            } else {
                precondition(body.contains("grant_type=refresh_token") && body.contains("refresh_token=first"))
                response = #"{"access_token":"fixture","refresh_token":"second","expires_in":3600}"#
            }
            return ExtensionResponse(status: 200, headers: [:], data: Data(response.utf8))
        }
        let callback = URL(string: account.redirect + "?code=sample&state=" + login.state)!
        try await accounts.connect(login, callback: callback)
        let event = await accounts.access(account, includeToken: false)
        precondition(event?.scopes == ["read"] && event?.token == nil)
        guard let access = await accounts.access(account, includeToken: true) else { fatalError("Missing connection") }
        let stored = try ExtensionSecrets.read(account.service, "account")
        precondition(stored?.contains("second") == true && access.token == "fixture")
        try await accounts.disconnect(account)
        let disconnected = try await OAuthAccounts().status(account)
        precondition(disconnected == nil)
        print("OAuth: verified simulated sign-in, deferred refresh, rotation and disconnect.")
        let ready = await ExtensionWorker.run(.init(source: source, action: "render",
            grants: [provider.permission], oauth: access))
        precondition(ready.item?.text == "read")
        var options = ExtensionHTTPOptions()
        for bad in ["https://api.example.org.other.com", "https://api.example.org:8443",
                    "https://other@api.example.org", "http://api.example.org"] {
            precondition((try? access.authorize(URL(string: bad)!, options: &options)) == nil)
        }
        let url = URL(string: "https://api.example.org/items")!
        options.headers = ["authorization": "override"]
        precondition((try? access.authorize(url, options: &options)) == nil)
        options.headers = ["Accept": "application/json"]
        try access.authorize(url, options: &options)
        precondition(options.headers == ["Accept": "application/json", "Authorization": "Bearer fixture"])
    }

    private static func checkDesktopPlayers() async throws {
        let bundle = "com.spotify.client"
        let notification = "com.spotify.client.PlaybackStateChanged"
        let source = try ExtensionResources.read("spotify.js")
        let inspection = await ExtensionWorker.run(.init(source: source, action: "inspect"))
        guard let manifest = inspection.manifest, let target = manifest.mediaTarget else {
            fatalError("Missing player manifest: \(inspection)")
        }
        precondition(target.bundleID == bundle && target.code == 0x73706679)
        precondition(manifest.playerFields == ["likes", "accentLikes"] && manifest.regularFields.isEmpty)
        precondition(manifest.fields["accentLikes"]?.enabledBy == "likes")
        precondition(manifest.oauth?.enabledBy == "likes")
        let audio = "audio:" + bundle
        let metadata = "notification:" + notification
        let exit = "exit:" + bundle
        let grants = Set(manifest.permissions)
        precondition(grants == ["media:provide", target.permission, "events:" + audio, "events:" + metadata,
                                "events:" + exit, "media:artwork:i.scdn.co", "network:api.spotify.com", "oauth:api.spotify.com"])
        let initial = await ExtensionWorker.run(.init(source: source, action: "render", grants: grants))
        precondition(initial.events == [audio, metadata, exit] && initial.item?.media == nil)
        func event(_ name: String, _ payload: String, after prior: ExtensionReply) async -> ExtensionReply {
            let result = await ExtensionWorker.run(.init(source: source, action: "event:" + name,
                grants: grants, state: prior.state, payload: payload))
            precondition(result.error == nil && result.commands.isEmpty, "\(result)")
            return result
        }
        let active = await event(audio, "true", after: initial)
        let uri = "spotify:track:0123456789012345678901"
        let actual = await event(metadata, #"{"Player State":"Playing","Name":"Title","Track ID":"\#(uri)","Has Artwork":true}"#, after: active)
        precondition(actual.item?.media?.title == "Title" && actual.item?.media?.artwork == nil)
        precondition(target.artworkHost == "i.scdn.co")
        let cover = "https://i.scdn.co/image/abc123"
        let details = #"{"Player State":"Playing","Name":"Title","Track ID":"\#(uri)","Album Art URL":"\#(cover)"}"#
        let art = await event(metadata, details, after: active)
        precondition(art.item?.media?.artwork == cover && art.item?.media?.buttons == nil)
        let mock = """
        taskbar.oauth.request = async (url, opts) => ({
          ok: url === "https://api.spotify.com/v1/me/library?uris=" + encodeURIComponent("\(uri)") &&
              opts.method === (taskbar.state.get("saved") ? "delete" : "put") &&
              opts.headers == null
        })
        """ + "\n" + source
        let connected = OAuthAccess(host: "api.spotify.com", scopes: ["user-library-modify"], token: nil)
        let readable = OAuthAccess(host: "api.spotify.com", scopes: manifest.oauth!.scopes, token: nil)
        let signed = OAuthAccess(host: "api.spotify.com", scopes: readable.scopes, token: "fake")
        let writable = OAuthAccess(host: "api.spotify.com", scopes: connected.scopes, token: "fake")
        let check = """
        taskbar.oauth.request = async (url, opts) => ({
          ok: opts.method === "get" && opts.headers == null &&
              url === "https://api.spotify.com/v1/me/library/contains?uris=" + encodeURIComponent("\(uri)"),
          json: () => [true]
        })
        """ + "\n" + source
        let pending = await ExtensionWorker.run(.init(source: check, action: "event:" + metadata, grants: grants, oauth: readable, state: active.state, payload: details))
        precondition(pending.item?.media?.buttons?.first?.id == "check:" + uri && pending.item?.refreshAt != nil)
        let readOnly = OAuthAccess(host: signed.host, scopes: ["user-library-read"], token: "fake")
        let restricted = await ExtensionWorker.run(.init(source: check, action: "render", grants: grants,
            oauth: readOnly, state: pending.state))
        precondition(restricted.error == nil && restricted.item?.media?.buttons == nil)
        let failure = """
        taskbar.oauth.request = async () => {
          console.log("request")
          return {status: 500}
        }
        """ + "\n" + source
        let once = await ExtensionWorker.run(.init(source: failure, action: "ui:media:button:check:" + uri,
            grants: grants, oauth: signed, state: pending.state))
        precondition(once.log == ["request"])
        let liked = await ExtensionWorker.run(.init(source: check, action: "render", grants: grants, oauth: signed, state: pending.state))
        precondition(liked.item?.media?.buttons?.first?.id == "remove:" + uri)
        precondition(liked.item?.media?.buttons?.first?.accent == false)
        var customized: [String: String] = [:]
        customized["accentLikes"] = "true"
        let tinted = await ExtensionWorker.run(.init(source: check, action: "render", settings: customized,
            grants: grants, oauth: readable, state: liked.state))
        precondition(tinted.item?.media?.buttons?.first?.accent == true)
        customized["likes"] = "false"
        let hidden = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:remove:" + uri, settings: customized,
            grants: grants.subtracting(["oauth:api.spotify.com"]), state: liked.state))
        precondition(hidden.error == nil && hidden.item?.media?.title == "Title" && hidden.item?.media?.buttons == nil)
        precondition(!hidden.observed.contains("oauth:api.spotify.com") && !hidden.observed.contains("network:api.spotify.com"))
        let restored = await ExtensionWorker.run(.init(source: check, action: "render", grants: grants, oauth: signed, state: hidden.state))
        precondition(restored.item?.media?.buttons?.first?.icon == "heart.fill")
        let cached = await ExtensionWorker.run(.init(source: check, action: "render", grants: grants, oauth: readable, state: liked.state))
        precondition(cached.item?.media?.buttons?.first?.icon == "heart.fill")
        let unliked = await ExtensionWorker.run(.init(source: check.replacingOccurrences(of: "() => [true]", with: "() => [false]"),
            action: "render", grants: grants, oauth: signed, state: pending.state))
        precondition(unliked.item?.media?.buttons?.first?.id == "save:" + uri)
        let unknown = await ExtensionWorker.run(.init(source: check, action: "render", grants: grants, oauth: readable, state: pending.state))
        precondition(unknown.item?.media?.buttons?.first?.id == "check:" + uri)
        precondition(unknown.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let retried = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:check:" + uri,
            grants: grants, oauth: signed, state: unknown.state))
        precondition(retried.item?.media?.buttons?.first?.icon == "heart.fill")
        let other = "spotify:track:9876543210987654321098"
        let changed = await ExtensionWorker.run(.init(source: check, action: "event:" + metadata, grants: grants, oauth: readable, state: liked.state, payload: details.replacingOccurrences(of: uri, with: other)))
        precondition(changed.item?.media?.buttons?.first?.id == "check:" + other)
        let nextLiked = await ExtensionWorker.run(.init(source: check.replacingOccurrences(of: uri, with: other),
            action: "render", grants: grants, oauth: signed, state: changed.state))
        precondition(nextLiked.item?.media?.buttons?.first?.id == "remove:" + other)
        precondition(nextLiked.item?.media?.buttons?.first?.icon == "heart.fill")
        let limited = await ExtensionWorker.run(.init(source: """
            taskbar.oauth.request = async () => ({ status: 429, headers: { "retry-after": "60" } })
            """ + "\n" + source, action: "render", grants: grants, oauth: signed, state: pending.state))
        let blocked = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:check:" + uri,
            grants: grants, oauth: signed, state: limited.state))
        precondition(blocked.item?.media?.buttons?.first?.id == "check:" + uri)
        precondition(blocked.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let withHeart = await ExtensionWorker.run(.init(source: mock, action: "render", grants: grants, oauth: connected, state: art.state))
        precondition(withHeart.item?.media?.buttons?.first?.icon == "plus.circle")
        let save = "ui:media:button:save:" + uri
        let failed = await ExtensionWorker.run(.init(source: mock, action: save, grants: grants, oauth: connected, state: withHeart.state))
        precondition(failed.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let saved = await ExtensionWorker.run(.init(source: mock, action: save, grants: grants, oauth: writable, state: failed.state))
        precondition(saved.item?.media?.buttons?.first?.icon == "heart.fill")
        let remove = "ui:media:button:remove:" + uri
        precondition(saved.item?.media?.buttons?.first?.id == "remove:" + uri)
        let stale = await ExtensionWorker.run(.init(source: mock, action: save, grants: grants, oauth: writable, state: saved.state))
        precondition(stale.item?.media?.buttons?.first?.icon == "heart.fill")
        let retry = await ExtensionWorker.run(.init(source: mock, action: remove, grants: grants, oauth: connected, state: saved.state))
        precondition(retry.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        precondition(retry.item?.media?.buttons?.first?.id == "remove:" + uri)
        let removed = await ExtensionWorker.run(.init(source: mock, action: remove, grants: grants, oauth: writable, state: retry.state))
        precondition(removed.item?.media?.buttons?.first?.icon == "heart")
        precondition(removed.item?.media?.buttons?.first?.id == "save:" + uri)
        let disconnected = await ExtensionWorker.run(.init(source: mock, action: "render", grants: grants, state: saved.state))
        precondition(disconnected.item?.media?.buttons == nil && disconnected.item?.media?.title == "Title")
        let reconnected = await ExtensionWorker.run(.init(source: mock, action: "render",
                                                          grants: grants, oauth: connected, state: disconnected.state))
        precondition(reconnected.item?.media?.buttons?.first?.icon == "plus.circle")
        let rejected = await ExtensionWorker.run(.init(source: source, action: "render",
            grants: grants.subtracting(["media:artwork:i.scdn.co"]), state: art.state))
        precondition(rejected.error != nil && rejected.item == nil)
        precondition(active.item?.media?.controls == [.open, .previous, .playPause, .next])
        let track = await event(metadata, #"{"Player State":"Playing","Name":" Track ","Artist":"Artist"}"#, after: active)
        precondition(track.item?.media?.title == "Track" && track.item?.refreshAt == nil)
        let lost = await event(audio, "false", after: track)
        precondition(lost.item?.refreshAt != nil)
        let resumed = await event(audio, "true", after: lost)
        precondition(resumed.item?.media?.title == "Track" && resumed.item?.refreshAt == nil)
        let paused = await event(metadata, #"{"Player State":"Paused"}"#, after: resumed)
        precondition(paused.item?.media?.playing == false && paused.item?.media?.artist == "Artist")
        let expired = await ExtensionWorker.run(.init(source: "Date.now = () => 4000000000000;\n" + source,
            action: "render", grants: grants, state: paused.state))
        precondition(expired.error == nil && expired.item?.media == nil)
        let idle = await ExtensionWorker.run(.init(source: source, action: "render", grants: grants, state: expired.state))
        precondition(idle.item != nil && idle.item?.media == nil)
        let stopped = await event(metadata, #"{"Player State":"Stopped"}"#, after: track)
        let title = String(repeating: "a", count: 255) + "🎧"
        let restarted = await event(metadata, "{\"Player State\":\"Playing\",\"Name\":\"\(title)\"}", after: stopped)
        precondition(restarted.item?.media?.title == title && restarted.item?.refreshAt == nil)
        let quit = await event(exit, "", after: track)
        precondition(stopped.item?.media == nil && quit.item?.media == nil)
        let invalid = #"taskbar.extension({name:"Bad",mediaTarget:{bundleID:"test",eventClass:"test"},render(){return {media:null}}})"#
        let denied = await ExtensionWorker.run(.init(source: invalid, action: "inspect"))
        precondition(denied.manifest == nil && denied.error != nil)
        print("Desktop media providers: verified permissions, commands, playback, recovery, expiry and exit.")
    }

    static func run() async throws {
        try checkSpotifyLogin()
        try await checkOAuthProvider()
        try await checkDesktopPlayers()
        func example(_ name: String) throws -> String {
            try String(contentsOfFile: "Examples/Extensions/\(name).taskbar/index.js", encoding: .utf8)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let path = root.path
        let test = root.appending(path: "index.js")
        try #"{"scripts":["helper.js"]}"#.write(to: root.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "const name = 'module'".write(to: root.appending(path: "helper.js"), atomically: true, encoding: .utf8)
        try "taskbar.extension({name,render(){return {text:name}}})".write(to: test, atomically: true, encoding: .utf8)
        let project = try ExtensionResources.source(test, id:"local.test.taskbar/index.js")
        let loaded = await ExtensionWorker.run(.init(source:project,action:"render"))
        precondition(loaded.item?.text == "module", "\(loaded)")

        // A valid render full of path separators can double in size if re-encoded
        // using Foundation's default slash escaping. Enforce the JS byte limit once.
        let paths = #"taskbar.extension({name:"Paths",render(){return {files:{preview:"/a".repeat(48000)}}}})"#
        let large = await ExtensionWorker.run(.init(source:paths,action:"render",grants:["files:context"]))
        precondition(large.item?.files?.preview?.count == 96000)
        let over = await ExtensionWorker.run(.init(source:paths.replacingOccurrences(of:"48000",with:"67000"),
                                                   action:"render",grants:["files:context"]))
        precondition(over.error?.contains("128 KB") == true)

        let legacyEvent = """
        taskbar.extension({
          name: "Legacy",
          onEvent(name, {status = "ok"} = {}) { taskbar.state.set("status", status) },
          render() { return {text: taskbar.state.get("status")} }
        })
        """
        let wake = await ExtensionWorker.run(.init(source: legacyEvent, action: "event:wake"))
        precondition(wake.item?.text == "ok")
        let vlc = try example("VLC")
        let activity = "audio:org.videolan.vlc"
        let mediaGrants: Set<String> = ["events:" + activity, "media:provide", "apps:launch"]
        var start = ExtensionRequest(source: vlc, action: "event:" + activity, grants: mediaGrants, payload: "true")
        let active = await ExtensionWorker.run(start)
        precondition(active.item?.media?.controls == [.open] && active.events == [activity], "VLC: \(active)")
        let open = await ExtensionWorker.run(.init(source: vlc, action: "ui:media:open", grants: mediaGrants, state: active.state))
        precondition(open.commands == [["launch", "org.videolan.vlc"]])
        start.grants.remove("media:provide")
        let refused = await ExtensionWorker.run(start)
        precondition(refused.error?.contains("media:provide") == true)
        start.grants = mediaGrants
        start.payload = "false"
        start.state = active.state
        let idle = await ExtensionWorker.run(start)
        precondition(idle.item != nil && idle.item?.media == nil && idle.error == nil)
        let git = try ExtensionResources.read("git.js")
        let browser = BrowserContext(directory: path, selection: path + "/helper.js", folder: false,
                                     tab: UUID(), pane: "left", split: true, tabs: 2)
        let terminalTool = """
        taskbar.extension({
          name:"Terminal", permissions:["files:context"],
          render(){ return {files:{toolbar:{id:"shell",title:"Terminal"}}} },
          onAction(id,path){ if(id === "shell" && path === null) taskbar.files.showTerminal() }
        })
        """
        var click = ExtensionRequest(source: terminalTool, action: "ui:shell", grants: ["files:context"],
                                     payload: "null", browser: browser)
        let unrelated = await ExtensionWorker.run(click)
        precondition(unrelated.error?.contains("Files action") == true && unrelated.commands.isEmpty)
        click.filesAction = true
        let opened = await ExtensionWorker.run(click)
        precondition(opened.error == nil && opened.commands == [["showTerminal", ""]])
        let denied = await ExtensionWorker.run(.init(source: git, action: "render", browser: browser))
        precondition(denied.error?.contains("files:context") == true, "\(denied)")
        let empty = await ExtensionWorker.run(.init(source: git, action: "render", grants: ["files:context"]))
        precondition(empty.item?.files == BrowserTools(), "\(empty)")
        let gitInit = Process()
        gitInit.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        gitInit.arguments = ["init", "-q", "-b", "check", path]
        try gitInit.run()
        gitInit.waitUntilExit()
        precondition(gitInit.terminationStatus == 0)
        let gitGrants: Set<String> = ["files:context", "process:/usr/bin/xcode-select", "process:/bin/test",
                                      "process:/usr/bin/git", "clipboard:write"]
        for status in [0, 1] {
            let unavailable = """
            taskbar.process.run = command => {
              console.log(command)
              return command === "/usr/bin/xcode-select" ? {status: \(status), stdout: "/missing"} : {status: 1}
            }
            """ + "\n" + git
            let missing = await ExtensionWorker.run(.init(source: unavailable, action: "render", grants: gitGrants, browser: browser))
            precondition(missing.error == nil && missing.item?.files == BrowserTools())
            precondition(missing.log == (status == 0 ? ["/usr/bin/xcode-select", "/bin/test"] : ["/usr/bin/xcode-select"]))
        }
        let automatic = await ExtensionWorker.run(.init(source: git, action: "render", grants: gitGrants, browser: browser))
        precondition(automatic.item?.files?.toolbar?.title == "check" && automatic.item?.files?.decorations == nil, "\(automatic)")
        precondition(automatic.item?.files?.toolbar?.placement == "path")
        let notice = automatic.item?.files?.notice
        precondition(notice?.action.id == "trust:" + path)
        let dismissed = await ExtensionWorker.run(.init(source: git, action: "ui:dismiss:" + path,
                                                        grants: gitGrants, browser: browser))
        precondition(dismissed.item?.files?.notice == nil && dismissed.item?.files?.toolbar?.title == "check")
        let trusted = await ExtensionWorker.run(.init(source: git, action: "ui:trust:" + path,
                                                      grants: gitGrants, state: dismissed.state, browser: browser))
        precondition(trusted.item?.files?.notice == nil && trusted.item?.files?.decorations?[path + "/helper.js"]?.text == "A")
        precondition(dismissed.storage.isEmpty && !trusted.storage.isEmpty)
        precondition(trusted.item?.files?.toolbar?.placement == "path")
        let args = ["repository":path, "tray":"true"]
        let status = await ExtensionWorker.run(.init(source: git, action: "event:browser", settings: args,
                                                    grants: gitGrants, browser: browser))
        precondition(status.item?.text == "check" && status.item?.files?.decorations?[path + "/helper.js"]?.text == "A", "\(status)")
        var gitPlugin = InstalledExtension(id: "builtin.git", file: test, source: git, enabled: true, item: trusted.item)
        precondition(!gitPlugin.hasBarControl)
        gitPlugin.item = status.item
        precondition(gitPlugin.hasBarControl)
        gitPlugin.enabled = false
        precondition(!gitPlugin.hasBarControl)
        let nested = root.appending(path: "nested folder")
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        let child = nested.appending(path: "note.txt")
        try "demo".write(to: child, atomically: true, encoding: .utf8)
        var next = browser
        next.directory = nested.path
        next.selection = child.path
        let childStatus = await ExtensionWorker.run(.init(source: git, action: "render",
                                                        storage: trusted.storage, grants: gitGrants, browser: next))
        precondition(childStatus.item?.files?.decorations?[child.path]?.text == "A", "\(childStatus)")
        // A fresh worker has no session state, only the saved checkout paths.
        precondition(childStatus.item?.files?.menu?.contains { $0.id == "forget:" + path } == true)
        let staged = Process()
        staged.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        staged.arguments = ["-C", path, "add", "--", "helper.js"]
        try staged.run()
        staged.waitUntilExit()
        precondition(staged.terminationStatus == 0)
        try "changed after staging".write(to: root.appending(path: "helper.js"), atomically: true, encoding: .utf8)
        let mixed = await ExtensionWorker.run(.init(source: git, action: "render", storage: trusted.storage,
                                                    grants: gitGrants, browser: browser))
        let mark = mixed.item?.files?.decorations?[path + "/helper.js"]
        precondition(mark?.text == "A" && mark?.color == "green" && mark?.tooltip == "Staged: Added\nUnstaged: Modified")
        precondition(mixed.item?.files?.decorations?[nested.path]?.tooltip == "Untracked: 1")

        // Git emits the old name as a separate NUL field after a rename.
        let sample = git + #"""

        const originalRun = run
        run = (dir, ...args) => args[0] === "status" ? {status:0,
          stdout:"## check\0R  new name\0old name\0 M edited\0M  staged\0MM both\0?? src/new\0UU src/conflict\0AA collision\0"
        } : originalRun(dir, ...args)
        """#
        let sampleReply = await ExtensionWorker.run(.init(source: sample, action: "render", storage: trusted.storage,
                                                          grants: gitGrants, browser: browser))
        let marks = sampleReply.item?.files?.decorations ?? [:]
        precondition(sampleReply.item?.files?.toolbar?.title == "check · 7", "\(sampleReply)")
        precondition(marks[path + "/new name"] == .init(text: "R", color: "blue", tooltip: "Staged: Renamed\nFrom: old name"))
        precondition(marks[path + "/old name"] == nil)
        precondition(marks[path + "/edited"] == .init(text: "M", color: "orange", tooltip: "Unstaged: Modified"))
        precondition(marks[path + "/staged"]?.tooltip == "Staged: Modified")
        precondition(marks[path + "/both"]?.tooltip == "Staged: Modified\nUnstaged: Modified")
        precondition(marks[path + "/src"] == .init(text: "•", color: "red", tooltip: "Conflicts: 1 · Untracked: 1"))
        precondition(marks[path + "/collision"]?.text == "!" && marks[path + "/collision"]?.color == "red")
        let forgotten = await ExtensionWorker.run(.init(source: git, action: "ui:forget:" + path,
            storage: trusted.storage, grants: gitGrants, browser: next))
        let reopened = await ExtensionWorker.run(.init(source: git, action: "render", storage: forgotten.storage,
            grants: gitGrants, browser: browser))
        precondition(reopened.item?.files?.notice == notice && reopened.item?.files?.decorations == nil)
        let copy = await ExtensionWorker.run(.init(source: git, action: "ui:relative", settings: args,
            grants: gitGrants, payload: "\"\(path)/helper.js\"", browser: browser))
        precondition(copy.commands == [["copy", "helper.js"]], "\(copy)")
        let listener = BrowserChannel.listen()!
        defer { close(listener); unlink(BrowserChannel.path(getpid())) }
        DispatchQueue.global().async { BrowserChannel.write(.context(browser.tab, browser), to: getpid()) }
        var readable = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        precondition(poll(&readable, 1, 1500) > 0)
        guard case let (sender, .context(_, received))? = BrowserChannel.read(listener),
              sender == getpid(), received == browser else { fatalError("Files channel round trip failed") }

        let files = try example("Files").replacingOccurrences(of:"~/Downloads",with:path)
        let access: Set<String> = ["files:read:\(path)/**","files:write:\(path)/**","clipboard:write"]
        let file = root.appending(path:"test.txt")
        let created = await ExtensionWorker.run(.init(source:files,action:"ui:new",grants:access,payload:#""test.txt""#,visible:true))
        precondition(fm.fileExists(atPath:file.path) && created.watches.contains(where: { $0.path == path }), "\(created)")
        precondition(created.item?.panel?.children?.contains(where: { $0.path == file.path }) == true, "\(created)")
        let copied = await ExtensionWorker.run(.init(source:files,action:"ui:copy",grants:access,payload:"\"\(file.path)\""))
        precondition(copied.commands == [["copy",file.path]])
        let link = root.appending(path:"escape")
        try fm.createSymbolicLink(at:link,withDestinationURL:root.deletingLastPathComponent())
        let scope = ExtensionAccess(grants:access)
        precondition((try? scope.file(path + "/..")) == nil && (try? scope.file(link.path)) == nil)
        let calendar = try example("Calendar") + """
        \ntaskbar.calendar.events = (from,to) => [
          {id:"1",title:"Example",start:+from,end:+to,url:"https://meet.google.com/example"},
          {id:"2",title:"Past",start:0,end:1,url:"https://meet.google.com/ended"}]
        """
        let grants: Set<String> = ["events:calendar","events:day"]
        let month = await ExtensionWorker.run(.init(source:calendar,action:"event:show",grants:grants,visible:true))
        let rows = month.item?.panel?.children ?? []
        precondition(rows.contains(where: { $0.columns == 7 }) && month.events == ["calendar","day"], "\(month)")
        precondition(rows.flatMap { $0.children ?? [] }.compactMap(\.action).filter { $0.hasPrefix("join:") } == ["join:1"])
        let join = await ExtensionWorker.run(.init(source:calendar,action:"ui:join:1",grants:grants,state:month.state))
        precondition(join.openURL?.absoluteString == "https://meet.google.com/example" && join.commands.first?.first == "closePanel")
        let controls = """
        const {ui} = taskbar
        taskbar.extension({ name: "Controls",
          settings: {show:{type:"boolean",default:true}, mode:{type:"select",default:"a",options:["a","b"]}},
          setup(){ taskbar.events.subscribe("windows") },
          onAction(id,value){ taskbar.state.set(id,value); taskbar.windows.activate(taskbar.windows.list()[0].id) },
          render(){return {
            text: taskbar.settings.show ? taskbar.settings.mode : "hidden",
            inline: [ui.icon("star"),ui.text("Hi",{weight:"bold"})],
            popover: {children:[ui.toggle("Test","test",{value:1}),ui.slider("Value","level"),
              ui.chart([0,2,1]),ui.gauge(0.7),ui.drop("Drop files","drop")]}
          }}
        })
        """
        let ui = await ExtensionWorker.run(.init(source:controls,action:"ui:level",settings:["mode":"b"],
            grants:["events:windows","windows:read","windows:activate"],payload:"0.5",windows:#"[{"id":"w1"}]"#))
        precondition(ui.state["level"] == "0.5" && ui.events.contains("windows") && ui.commands == [["activate","w1"]])
        precondition(ui.item?.text == "b" && ui.item?.inline?.count == 2 && ui.item?.panel?.children?.count == 5)
        let echo = await ExtensionWorker.run(.init(source:"""
           taskbar.extension({name:"Echo",render(){return {text:taskbar.process.run("/bin/cat",[],"hello").stdout}}})
           """,action:"render",grants:["process:/bin/cat"]))
        precondition(echo.item?.text == "hello", "\(echo)")
        let credit = try example("Credits") + """
        \ntaskbar.fetchJSON = async (url, opts) => {
          if (opts.headers.Authorization !== "Bearer fixture") throw Error("missing auth")
          return {data:{total_credits:10,total_usage:2.41}}
        }
        """
        let inspect = await ExtensionWorker.run(.init(source:credit,action:"inspect"))
        precondition(inspect.manifest?.permissions.contains("secret:key") == true)
        let result = await ExtensionWorker.run(.init(source:credit,action:"render",grants:["secret:key"],
            secrets:["key":"fixture"],published:["codex":#"{"percent":21,"detail":"5h"}"#]))
        precondition(result.item?.text == "$7.59" && result.item?.panel?.children?.filter({ $0.type == "column" }).count == 2, "\(result)")
        precondition(result.storage.isEmpty && !result.state.values.contains(where: { $0.contains("fixture") }))
        let url = URL(string:"https://example.com")!
        let request = try ExtensionHTTP.request(url,options:.init(method:"post", headers:["Authorization":"Bearer fixture"],body:"test"))
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture")
        for (key,value) in [("X-A","a\r\nb"),("Host","other")] {
            precondition((try? ExtensionHTTP.request(url,options:.init(headers:[key:value]))) == nil)
        }
        for method in ["secrets.key","process.spawn('/bin/sleep')","fs.list('~')","calendar.calendars()","clipboard.read()","windows.list()"] {
            let denied = await ExtensionWorker.run(.init(source:"taskbar.extension({name:'Test',render(){return {text:taskbar.\(method)}}})",action:"render"))
            precondition(denied.error?.contains("Access denied") == true,"\(denied)")
        }
        let legacy = await ExtensionWorker.run(.init(source:"taskbar.extension({name:'Test',render(){return {text:String(taskbar.usage.codex()?.percent)}}})",
            action:"render",published:["codex":#"{"percent":21,"resetsAt":1}"#]))
        precondition(legacy.item?.text == "undefined")
        let cmd = Bundle.main.executableURL!.path
        let record = root.appending(path:"pid")
        let source = """
        taskbar.extension({name:"Test",render(){
          taskbar.process.spawn(\(String(reflecting:cmd)), ["--child-test", \(String(reflecting:record.path))])
          while(true){}
        }})
        """
        let task = Task { await ExtensionWorker.run(.init(source:source,action:"render",grants:["process:" + cmd])) }
        defer { task.cancel() }
        for _ in 0..<150 where !fm.fileExists(atPath:record.path) { try await Task.sleep(for:.milliseconds(20)) }
        let pid = Int32(try String(contentsOf:record,encoding:.utf8))!
        task.cancel()
        _ = await task.value
        for _ in 0..<100 where kill(pid,0) == 0 { try await Task.sleep(for:.milliseconds(20)) }
        precondition(kill(pid,0) == -1 && errno == ESRCH)
        print("Plugin API checks passed")
    }
}
