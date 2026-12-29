import Foundation

enum PluginAPIChecks {
    private static func checkSpotifyLogin() throws {
        let login = SpotifyAuthorization(clientID: "test")
        let params = URLComponents(url: login.url, resolvingAgainstBaseURL: false)!.queryItems!
        let query = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value!) })
        precondition(query["code_challenge_method"] == "S256" && query["code_challenge"]?.count == 43)
        precondition(query["scope"] == "user-library-modify user-library-read" && !login.url.absoluteString.contains(login.verifier))
        let redirect = SpotifyAuthorization.redirect
        let state = login.state
        let valid = URL(string: "\(redirect)?code=a%2Bb&state=\(state)")!
        let exchange = try login.exchange(valid)
        precondition(exchange["code_verifier"] == login.verifier && exchange["code"] == "a+b")
        precondition(SpotifyAuthorization.form(exchange).contains("code=a%2Bb"))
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
        typealias Credentials = SpotifyAuthorization.Credentials
        let first = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-library-modify"}"#.utf8)
        let session = try Credentials(clientID: "test", data: first)
        precondition(session.renewal["refresh_token"] == "b" && session.expires > Date())
        let renewed = Data(#"{"access_token":"c","expires_in":3600}"#.utf8)
        let next = try Credentials(clientID: "test", data: renewed, previous: session)
        precondition(session.canRead == false && next.canRead == false)
        let both = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-library-read user-library-modify"}"#.utf8)
        let reader = try Credentials(clientID: "test", data: both)
        let refreshed = try Credentials(clientID: "test", data: renewed, previous: reader)
        precondition(reader.canRead == true && refreshed.canRead == true)
        let legacy = Data(#"{"clientID":"test","access":"a","refresh":"b","expires":100}"#.utf8)
        let existing = try JSONDecoder().decode(Credentials.self, from: legacy)
        precondition(existing.canRead == nil)
        precondition(next.refresh == "b" && next.access == "c")
        precondition((try? Credentials(clientID: "test", data: renewed)) == nil)
        let denied = Data(#"{"access_token":"a","refresh_token":"b","expires_in":3600,"scope":"user-read-private"}"#.utf8)
        precondition((try? Credentials(clientID: "test", data: denied)) == nil)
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
        let audio = "audio:" + bundle
        let metadata = "notification:" + notification
        let exit = "exit:" + bundle
        let grants = Set(manifest.permissions)
        precondition(grants == ["media:provide", target.permission, "events:" + audio, "events:" + metadata,
                                "events:" + exit, "media:artwork:i.scdn.co", "network:api.spotify.com", "secret:token"])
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
        taskbar.http.request = async (url, opts) => ({
          ok: url === "https://api.spotify.com/v1/me/library?uris=" + encodeURIComponent("\(uri)") &&
              opts.method === (taskbar.state.get("saved") ? "delete" : "put") &&
              opts.headers.Authorization === "Bearer fake"
        })
        """ + "\n" + source
        let connected = ["spotifyConnected": "true"]
        let readable = ["spotifyConnected": "true", "spotifyRead": "true"]
        let lookup = readable.merging(["spotifyLookup": "true"]) { _, value in value }
        let check = """
        taskbar.http.request = async (url, opts) => ({
          ok: opts.method === "get" && opts.headers.Authorization === "Bearer fake" &&
              url === "https://api.spotify.com/v1/me/library/contains?uris=" + encodeURIComponent("\(uri)"),
          json: () => [true]
        })
        """ + "\n" + source
        let pending = await ExtensionWorker.run(.init(source: check, action: "event:" + metadata, settings: readable,
            grants: grants, state: active.state, payload: details))
        precondition(pending.item?.media?.buttons?.first?.id == "check:" + uri && pending.item?.refreshAt != nil)
        let liked = await ExtensionWorker.run(.init(source: check, action: "render", settings: lookup,
            grants: grants, secrets: ["token":"fake"], state: pending.state))
        precondition(liked.item?.media?.buttons?.first?.id == "remove:" + uri)
        let hidden = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:remove:" + uri,
            grants: grants.subtracting(["secret:token"]), state: liked.state))
        precondition(hidden.error == nil && hidden.item?.media?.title == "Title" && hidden.item?.media?.buttons == nil)
        precondition(!hidden.observed.contains("secret:token") && !hidden.observed.contains("network:api.spotify.com"))
        let restored = await ExtensionWorker.run(.init(source: check, action: "render", settings: lookup,
            grants: grants, secrets: ["token":"fake"], state: hidden.state))
        precondition(restored.item?.media?.buttons?.first?.icon == "heart.fill")
        let cached = await ExtensionWorker.run(.init(source: check, action: "render", settings: lookup,
            grants: grants, state: liked.state))
        precondition(cached.item?.media?.buttons?.first?.icon == "heart.fill")
        let unliked = await ExtensionWorker.run(.init(source: check.replacingOccurrences(of: "() => [true]", with: "() => [false]"),
            action: "render", settings: lookup, grants: grants, secrets: ["token":"fake"], state: pending.state))
        precondition(unliked.item?.media?.buttons?.first?.id == "save:" + uri)
        let unknown = await ExtensionWorker.run(.init(source: check, action: "render", settings: lookup,
            grants: grants, state: pending.state))
        precondition(unknown.item?.media?.buttons?.first?.id == "check:" + uri)
        precondition(unknown.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let retried = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:check:" + uri,
            settings: readable, grants: grants, secrets: ["token":"fake"], state: unknown.state))
        precondition(retried.item?.media?.buttons?.first?.icon == "heart.fill")
        let other = "spotify:track:9876543210987654321098"
        let changed = await ExtensionWorker.run(.init(source: check, action: "event:" + metadata, settings: readable,
            grants: grants, state: liked.state, payload: details.replacingOccurrences(of: uri, with: other)))
        precondition(changed.item?.media?.buttons?.first?.id == "check:" + other)
        let limited = await ExtensionWorker.run(.init(source: """
            taskbar.http.request = async () => ({ status: 429, headers: { "retry-after": "60" } })
            """ + "\n" + source, action: "render", settings: lookup, grants: grants,
            secrets: ["token":"fake"], state: pending.state))
        let blocked = await ExtensionWorker.run(.init(source: check, action: "ui:media:button:check:" + uri,
            settings: readable, grants: grants, secrets: ["token":"fake"], state: limited.state))
        precondition(blocked.item?.media?.buttons?.first?.id == "check:" + uri)
        precondition(blocked.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let withHeart = await ExtensionWorker.run(.init(source: mock, action: "render", settings: connected,
                                                        grants: grants, state: art.state))
        precondition(withHeart.item?.media?.buttons?.first?.icon == "heart")
        let save = "ui:media:button:save:" + uri
        let failed = await ExtensionWorker.run(.init(source: mock, action: save, settings: connected,
                                                    grants: grants, state: withHeart.state))
        precondition(failed.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        let saved = await ExtensionWorker.run(.init(source: mock, action: save, settings: connected,
                                                    grants: grants, secrets: ["token":"fake"], state: failed.state))
        precondition(saved.item?.media?.buttons?.first?.icon == "heart.fill")
        let remove = "ui:media:button:remove:" + uri
        precondition(saved.item?.media?.buttons?.first?.id == "remove:" + uri)
        let stale = await ExtensionWorker.run(.init(source: mock, action: save, settings: connected,
                                                    grants: grants, secrets: ["token":"fake"], state: saved.state))
        precondition(stale.item?.media?.buttons?.first?.icon == "heart.fill")
        let retry = await ExtensionWorker.run(.init(source: mock, action: remove, settings: connected,
                                                    grants: grants, secrets: ["token":"expired"], state: saved.state))
        precondition(retry.item?.media?.buttons?.first?.icon == "exclamationmark.triangle")
        precondition(retry.item?.media?.buttons?.first?.id == "remove:" + uri)
        let removed = await ExtensionWorker.run(.init(source: mock, action: remove, settings: connected,
                                                      grants: grants, secrets: ["token":"fake"], state: retry.state))
        precondition(removed.item?.media?.buttons?.first?.icon == "heart")
        precondition(removed.item?.media?.buttons?.first?.id == "save:" + uri)
        let disconnected = await ExtensionWorker.run(.init(source: mock, action: "render", grants: grants, state: saved.state))
        precondition(disconnected.item?.media?.buttons == nil && disconnected.item?.media?.title == "Title")
        let reconnected = await ExtensionWorker.run(.init(source: mock, action: "render", settings: connected,
                                                          grants: grants, state: disconnected.state))
        precondition(reconnected.item?.media?.buttons?.first?.icon == "heart")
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
        let git = try example("Git")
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
        let gitGrants: Set<String> = ["files:context", "process:/usr/bin/git", "clipboard:write"]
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
        var gitPlugin = InstalledExtension(id: "local.git", file: test, source: git, enabled: true, item: trusted.item)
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
