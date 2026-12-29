import Foundation

@main
struct ExtensionChecks {
    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst() == ["--extension-worker"] {
            ExtensionWorker.main()
            return
        }
        if CommandLine.arguments.dropFirst() == ["app-server", "--listen", "stdio://"] {
            UsageChecks.respondToClient()
            return
        }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--child-test" {
            try String(getpid()).write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
            sleep(30)
            return
        }
        try await PluginAPIChecks.run()
        let executable = "/Users/Test's folder/Taskbar.app/Contents/MacOS/Taskbar"
        let config = try ExtensionGuide.config(executable: executable)
        let json = try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: [String: [String: Any]]]
        let server = json?["mcpServers"]?["taskbar"]
        precondition(server?["command"] as? String == executable && server?["args"] as? [String] == ["--mcp"])
        precondition(ExtensionGuide.prompt(executable: executable).contains("Test'\\''s folder"))
        let starter = try ExtensionResources.read("starter.js")
        var request = ExtensionRequest(source: starter, action: "inspect")
        var result = await ExtensionWorker.run(request)
        precondition(result.manifest?.permissions == ["storage"] && result.observed.isEmpty, "\(result)")
        request = ExtensionRequest(source: starter, action: "click", settings: ["label": "Tasks"])
        result = await ExtensionWorker.run(request)
        precondition(result.item?.text == "Tasks 1" && result.storage["count"] == "1" && result.observed == ["storage"])
        precondition(result.log == ["Count 1"] && result.item?.menu.first?.id == "reset")
        request = ExtensionRequest(source: starter, action: "menu:reset", storage: result.storage)
        result = await ExtensionWorker.run(request)
        precondition(result.item?.text == "Count 0")
        try await UsageChecks.run()
        let script = """
        taskbar.extension({ name: "Test", async render() {
          const value = await Promise.resolve("OK")
          return { text: value, badge: true, popover: "Info" }
        }, onClick() { taskbar.openURL("https://example.com") } })
        """
        result = await ExtensionWorker.run(ExtensionRequest(source: script, action: "click"))
        precondition(result.item?.text == "OK" && result.item?.badge == true && result.item?.popover == "Info")
        precondition(result.observed == ["open:example.com"] && result.openURL?.host == "example.com")
        for action in ["click", "menu:test"] {
            let phase = """
            taskbar.extension({ name: "Phase",
              async onClick() { await Promise.resolve(); taskbar.openURL("https://example.com") },
              onMenu() { taskbar.openURL("https://example.com") },
              render() {
                try { taskbar.openSettings("battery") } catch { return {text: "blocked"} }
                return {text: "unexpected"}
              }
            })
            """
            let reply = await ExtensionWorker.run(ExtensionRequest(source: phase, action: action))
            precondition(reply.item?.text == "blocked" && reply.openURL?.host == "example.com")
        }
        let oversized = """
        taskbar.extension({name:"Test",render(){
          try { taskbar.storage.set("large","x".repeat(20000)) } catch (e) { console.log(e) }
          return {text:"ok"}
        }})
        """
        result = await ExtensionWorker.run(ExtensionRequest(source: oversized, action: "render"))
        precondition(result.storage.isEmpty && result.log.first?.contains("16 KB") == true)
        for source in ["invalid (", "taskbar.extension({name:'Oops',render(){throw Error('broken')}})",
                       "taskbar.extension({name:'Oops',render(){taskbar.openURL('https://example.com')}})",
                       "taskbar.extension({name:'Oops',async render(){await taskbar.fetchJSON('file:///etc/hosts')}})"] {
            let invalid = await ExtensionWorker.run(ExtensionRequest(source: source, action: "render"))
            precondition(invalid.error != nil && invalid.openURL == nil)
        }

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let suite = "io.taskbar.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appending(path: "test.js")
        try starter.write(to: file, atomically: true, encoding: .utf8)
        defaults.set(true, forKey: "showClaude")
        defaults.set(false, forKey: "spotifyLikes")
        defaults.set(true, forKey: "spotifyAccentLikes")
        let manager = ExtensionStore(directory: directory, defaults: defaults)
        precondition(manager.trailing.prefix(2) == ["media", "pins"])
        let legacy = ["launcher", "windows", "files", "pins", "sound", "clock"]
        defaults.set(legacy, forKey: "barOrder")
        let upgraded = ExtensionStore(directory: directory, defaults: defaults)
        precondition(upgraded.trailing.prefix(3) == ["files", "media", "pins"])
        let custom = legacy + ["media"]
        defaults.set(custom, forKey: "barOrder")
        precondition(ExtensionStore(directory: directory, defaults: defaults).order == custom)
        defaults.removeObject(forKey: "barOrder")
        let projectName = #"Bill's "Focus""#
        let project = try manager.createProject(named: projectName)
        let projectID = "local.\(projectName).taskbar/index.js"
        let index = project.appending(path: "index.js")
        let example = try String(contentsOf: index, encoding: .utf8)
        let types = try String(contentsOf: project.appending(path: "taskbar.d.ts"), encoding: .utf8)
        let readme = try String(contentsOf: project.appending(path: "README.md"), encoding: .utf8)
        let bundledTypes = try ExtensionResources.read("taskbar.d.ts")
        precondition(types == bundledTypes && readme.contains("index.js") && readme.contains("taskbar.d.ts"))
        for invalid in ["", "  ", "../escape", ".hidden", "a:b", projectName] {
            do {
                _ = try manager.createProject(named: invalid)
                fatalError("Created a project with an invalid or duplicate name")
            } catch {}
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(entries.count == 2)
        try starter.write(to: project.appending(path: "extra.js"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: directory.appending(path: "link.taskbar"), withDestinationURL: project)
        manager.start()
        defer { manager.stop() }
        let id = "local.test.js"
        func wait(_ condition: () -> Bool, line: Int = #line) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            fatalError("Extension check timed out at line \(line): \(manager.plugins[id]?.error ?? "no error")")
        }
        try await wait { manager.plugins[id]?.manifest != nil && manager.plugins["builtin.claude"]?.item != nil }
        try await wait { manager.plugins[projectID]?.manifest?.name == projectName }
        precondition(manager.plugins[projectID]?.enabled == false && manager.plugins.count == 6)
        try await wait { manager.plugins["builtin.git"]?.item != nil }
        precondition(manager.plugins["builtin.git"]?.enabled == true && !manager.layoutControls.contains("builtin.git"))
        try await wait { AudioMixer.shared.watchesPlayback }
        let player = "builtin.spotify"
        try await wait { manager.plugins[player]?.events.count == 3 }
        precondition(manager.plugins[player]?.mediaTarget != nil)
        precondition(manager.mediaSources == [player])
        precondition(!manager.layoutControls.contains(player) && !manager.layoutControls.contains(projectID))
        let options = manager.settings(player)
        precondition(options["likes"] == "false" && options["accentLikes"] == "true")
        precondition(manager.plugins[player]?.manifest?.oauth?.enabledBy == "likes" && options["likes"] == "false")
        manager.setPlayerOption(true, key: "likes", id: player)
        let restored = ExtensionStore(directory: directory, defaults: defaults).settings(player)
        precondition(restored["likes"] == "true" && restored["accentLikes"] == "true")
        precondition(manager.mediaSources == [player] && AudioMixer.shared.watchesPlayback)
        manager.setEnabled(false, id: player)
        precondition(manager.mediaSources.isEmpty && !AudioMixer.shared.watchesPlayback)
        precondition(manager.plugins[player]?.mediaTarget == nil && manager.plugins[player]?.item == nil)
        manager.setEnabled(true, id: projectID)
        try await wait { manager.plugins[projectID]?.item?.text == "Count 0" }
        precondition(manager.layoutControls.contains(projectID))
        manager.run(projectID, action: "click")
        try await wait { manager.plugins[projectID]?.item?.text == "Count 1" }
        let helper = project.appending(path: "extra.js")
        try "const title = 'Before'".write(to: helper, atomically: true, encoding: .utf8)
        try #"{"scripts":["extra.js"]}"#.write(to: project.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "taskbar.extension({name:title,render(){return {text:title}}})".write(to: index, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[projectID]?.item?.text == "Before" }
        try "const title = 'After'".write(to: helper, atomically: false, encoding: .utf8)
        try await wait { manager.plugins[projectID]?.item?.text == "After" }
        try "taskbar.extension({name:title,permissions:['windows:read'],render(){return {text:'ready'}}})"
            .write(to: index, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[projectID]?.enabled == false }
        manager.setEnabled(true, id: projectID)
        precondition(manager.plugins[projectID]?.enabled == false)
        manager.setEnabled(true, id: projectID, approving: ["windows:read"])
        try await wait { manager.plugins[projectID]?.item?.text == "ready" }
        // A second render must wake up without another file change.
        let periodic = """
        taskbar.extension({name:"Clock", permissions:["storage"], refresh:"1s", render(){
          const n = Number(taskbar.storage.get("ticks") || "0")
          taskbar.storage.set("ticks", String(n + 1))
          return {text: "Tick " + n}
        }})
        """
        try periodic.write(to: index, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[projectID]?.manifest?.name == "Clock" }
        manager.setEnabled(true, id: projectID)
        try await wait { manager.plugins[projectID]?.item?.text == "Tick 1" }
        try example.replacingOccurrences(of: #""Count""#, with: #""Tasks""#).write(to: index, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[projectID]?.item?.text == "Tasks 1" }
        for protected in ["builtin.codex", "builtin.claude", "builtin.spotify", "builtin.git", "unknown"] {
            precondition((try? manager.removal(for: protected)) == nil)
        }
        let removal = try manager.removal(for: projectID)
        precondition(removal.isProject && removal.target.resolvingSymlinksInPath().path == project.resolvingSymlinksInPath().path,
                     "\(removal.target) vs \(project)")
        manager.setPresented(true, id: projectID)
        manager.setDisplays(true, id: projectID)
        do {
            try manager.remove(removal) { _ in throw CocoaError(.fileWriteNoPermission) }
            fatalError("The failed Trash operation should have thrown")
        } catch CocoaError.fileWriteNoPermission {}
        precondition(manager.plugins[projectID]?.enabled == true && manager.order.contains(projectID))
        let trash = directory.appending(path: ".trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        func moveToTrash(_ item: URL) throws {
            try FileManager.default.moveItem(at: item, to: trash.appending(component: item.lastPathComponent))
        }
        precondition(manager.layoutControls.contains(projectID))
        manager.run(projectID, action: "click")
        try manager.remove(removal, moveToTrash: moveToTrash)
        precondition(manager.plugins[projectID] == nil && !manager.order.contains(projectID))
        precondition(FileManager.default.fileExists(atPath: trash.appending(component: project.lastPathComponent)
            .appending(path: "extra.js").path))
        precondition(FileManager.default.fileExists(atPath: file.path))
        for key in ["enabled", "present", "displays"] {
            precondition(defaults.object(forKey: "extension." + key + "." + projectID) == nil)
        }
        precondition(defaults.dictionary(forKey: "extension.storage." + projectID)?["count"] as? String == "1")
        print("Projects: verified scaffolding, naming, discovery, isolation, live edits and removal.")
        precondition(manager.plugins[id]?.enabled == false && manager.plugins["builtin.codex"]?.enabled == false)
        manager.setEnabled(true, id: id)
        try await wait { manager.plugins[id]?.item?.text == "Count 0" }
        manager.refresh(id)
        manager.run(id, action: "click")
        manager.run(id, action: "click")
        try await wait { manager.plugins[id]?.item?.text == "Count 2" }
        manager.move([manager.order.firstIndex(of: id)!], to: 0)
        let reopened = ExtensionStore(directory: directory, defaults: defaults)
        precondition(reopened.leading.first == id && reopened.trailing.contains("clock"))
        let initialOrder = reopened.order
        for control in initialOrder where control != "windows" {
            let wasLeading = reopened.leading.contains(control)
            let from = reopened.order.firstIndex(of: control)!
            reopened.move([from], to: wasLeading ? reopened.order.count : 0)
            let saved = ExtensionStore(directory: directory, defaults: defaults)
            precondition(saved.leading.contains(control) != wasLeading)
            precondition(saved.trailing.contains(control) == wasLeading)
            precondition(saved.order.count == initialOrder.count && Set(saved.order) == Set(initialOrder))
            let moved = reopened.order.firstIndex(of: control)!
            reopened.move([moved], to: moved < from ? from + 1 : from)
            precondition(reopened.order == initialOrder)
        }
        print("Layout: every control crossed Windows, persisted and returned to its original position.")
        try "bad (".write(to: file, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[id]?.error != nil }
        let updated = starter.replacingOccurrences(of: #"["storage"]"#, with: "[]")
        try updated.write(to: file, atomically: true, encoding: .utf8)
        try await wait { manager.plugins[id]?.item?.text == "Count 2" }
        precondition(manager.plugins[id]?.undeclared == ["storage"])
        manager.setEnabled(false, id: id)
        precondition(manager.plugins[id]?.item == nil)
        manager.setEnabled(true, id: id)
        manager.setPresented(true, id: id)
        let note = "net.taskbar.test." + UUID().uuidString
        let provider = """
        taskbar.extension({
          name: "Test player",
          settings: {
            caption: "Test",
            star: {type:"boolean", player:true, default:false, label:"Star"}
          },
          permissions: ["media:provide", "events:notification:\(note)", "events:audio:net.taskbar.fixture"],
          setup() {
            taskbar.events.subscribe("notification:\(note)")
            taskbar.events.subscribe("audio:net.taskbar.fixture")
          },
          onEvent(name, data) {
            if (name.startsWith("audio:")) taskbar.state.set("active", data)
            else if (data.title) taskbar.state.set("track", data.title)
            else taskbar.state.set("paused", data.paused)
          },
          onAction(id) { taskbar.state.set("paused", id === "media:playPause") },
          render() {
            const title = taskbar.state.get("track")
            const buttons = [{id:"star", icon:"star", label:"Star", accent:taskbar.settings.star}]
            return { media: title ? {title, buttons, playing: !taskbar.state.get("paused"), controls: ["playPause"]} : null }
          }
        })
        """
        try provider.write(to: directory.appending(path: "player.js"), atomically: true, encoding: .utf8)
        let providerID = "local.player.js"
        try await wait { manager.plugins[providerID]?.manifest != nil }
        manager.setEnabled(true, id: providerID, approving: ["media:provide", "events:notification:" + note, "events:audio:net.taskbar.fixture"])
        try await wait { manager.plugins[providerID]?.events.contains("notification:" + note) == true }
        try await wait { manager.plugins[providerID]?.state["active"] == "false" }
        precondition(manager.plugins[providerID]?.manifest?.regularFields == ["caption"])
        manager.setPlayerOption(true, key: "star", id: providerID)
        let savedSettings = await manager.saveSettings(["caption":"Music", "star":"false"], id: providerID)
        precondition(manager.settings(providerID) == ["caption":"Music", "star":"true"])
        precondition(savedSettings)
        try await wait { manager.plugins[providerID]?.state["active"] == "false" }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(note), object: nil,
            userInfo: ["title": "Sample"], deliverImmediately: true)
        try await wait { manager.plugins[providerID]?.item?.media?.title == "Sample" }
        precondition(manager.mediaSources == [providerID])
        var failed = manager.plugins[id]!
        failed.item = nil
        failed.error = "Temporary error"
        precondition(failed.hasBarControl)
        precondition(manager.plugins[providerID]?.item?.media?.buttons?.first?.accent == true)
        manager.setPlayerOption(false, key: "star", id: providerID)
        try await wait { manager.plugins[providerID]?.item?.media?.buttons?.first?.accent == false }
        manager.resetSession(providerID, preserving: ["track"])
        try await wait { manager.plugins[providerID]?.state["active"] == "false" }
        precondition(manager.plugins[providerID]?.mediaSession?.track.title == "Sample")
        precondition(manager.plugins[providerID]?.mediaSession?.target == nil)
        precondition(AudioMixer.shared.watchesPlayback)
        let notification = "event:notification:" + note
        manager.run(providerID, action: "render")
        manager.run(providerID, action: notification, payload: #"{"title":"Next"}"#)
        manager.run(providerID, action: notification, payload: #"{"paused":true}"#)
        try await wait { manager.plugins[providerID]?.item?.media?.playing == false }
        precondition(manager.plugins[providerID]?.item?.media?.title == "Next")
        manager.run(providerID, action: notification, payload: #"{"paused":false}"#)
        try await wait { manager.plugins[providerID]?.item?.media?.playing == true }
        manager.run(providerID, action: "ui:media:playPause")
        try await wait { manager.plugins[providerID]?.item?.media?.playing == false }
        manager.setEnabled(false, id: providerID)
        precondition(manager.plugins[providerID]?.item == nil && !AudioMixer.shared.watchesPlayback)
        print("Media: verified named event delivery, shared player controls and disable.")
        manager.stop()
        try FileManager.default.removeItem(at: file)
        let legacyGit = directory.appending(path: "Git.taskbar")
        try FileManager.default.createDirectory(at: legacyGit, withIntermediateDirectories: false)
        try starter.write(to: legacyGit.appending(path: "index.js"), atomically: true, encoding: .utf8)
        reopened.start()
        defer { reopened.stop() }
        try await wait { !reopened.order.contains(id) }
        try await wait { reopened.plugins["builtin.spotify"]?.manifest != nil }
        precondition(reopened.plugins["builtin.spotify"]?.enabled == false)
        try await wait { reopened.plugins["local.Git.taskbar/index.js"]?.manifest != nil }
        precondition(reopened.plugins["builtin.git"]?.enabled == false)
        reopened.setEnabled(true, id: "builtin.spotify")
        try await wait { reopened.plugins["builtin.spotify"]?.events.count == 3 }
        precondition(reopened.plugins["builtin.music"] == nil)
        try starter.write(to: file, atomically: true, encoding: .utf8)
        try await wait { reopened.plugins[id]?.manifest != nil }
        precondition(reopened.plugins[id]?.enabled == false && reopened.plugins[id]?.present == false)
        let original = try reopened.removal(for: id)
        precondition(!original.isProject && original.target.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path)
        try FileManager.default.moveItem(at: file, to: directory.appending(path: ".previous"))
        try starter.write(to: file, atomically: true, encoding: .utf8)
        do {
            try reopened.remove(original, moveToTrash: moveToTrash)
            fatalError("A replaced file should require fresh confirmation")
        } catch {}
        try reopened.remove(reopened.removal(for: id), moveToTrash: moveToTrash)
        precondition(reopened.plugins[id] == nil && !reopened.order.contains(id))
        precondition(FileManager.default.fileExists(atPath: trash.appending(path: "test.js").path))
        print("Removal: verified project and single-file moves, built-in protection, failure and replacement.")
        let hang = ExtensionRequest(source: "while(true){}", action: "inspect")
        async let timeout = ExtensionWorker.run(hang)
        // Exceed the scheduler's four workers and queue clicks while one script hangs.
        let names = (0..<8).map { "counter-\($0).js" }
        let counters = names.map { "local." + $0 }
        for name in names {
            try starter.write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
        }
        try await wait { counters.allSatisfy { reopened.plugins[$0]?.manifest != nil } }
        for counter in counters { reopened.setEnabled(true, id: counter) }
        try await wait { counters.allSatisfy { reopened.plugins[$0]?.item?.text == "Count 0" } }
        for (index, counter) in counters.enumerated() {
            for _ in 0...index { reopened.run(counter, action: "click") }
        }
        try await wait {
            counters.enumerated().allSatisfy { index, counter in
                reopened.plugins[counter]?.item?.text == "Count \(index + 1)"
            }
        }
        print("Concurrency: eight independent extensions processed 36 queued clicks.")
        let burst = counters[1]
        for _ in 0..<25 { reopened.run(burst, action: "click") }
        try await wait { reopened.plugins[burst]?.item?.text == "Count 27" }
        for _ in 0..<25 { reopened.run(burst, action: "click") }
        reopened.run(burst, action: "menu:reset")
        reopened.run(burst, action: "click")
        try await wait { reopened.plugins[burst]?.item?.text == "Count 1" }
        let stopped = await timeout
        precondition(stopped.error?.contains("timed out") == true, "\(stopped)")
        print("Extensions: verified JS actions, access reporting, isolation, timeout, usage migration, layout and hot reload.")
    }
}
