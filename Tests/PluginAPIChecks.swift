import Foundation

enum PluginAPIChecks {
    static func run() async throws {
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
