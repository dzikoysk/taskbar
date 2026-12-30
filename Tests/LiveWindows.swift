import AppKit

// Run separately from the desktop suite. Never post events or inspect other apps.
@main @MainActor
final class LiveWindows: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var samples: [NSWindow] = []
    private var lastState = ""
    private var heldSequence: [String] = []
    private var firstPress: TimeInterval?
    private var passed = false

    static func main() {
        let app = NSApplication.shared
        NSWindow.allowsAutomaticWindowTabbing = false
        let fixture = LiveWindows()
        app.delegate = fixture
        app.setActivationPolicy(.regular)
        withExtendedLifetime(fixture) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first else { exit(1) }
        let visible = screen.visibleFrame
        if CommandLine.arguments.contains("--zoom") {
            Task { await checkZoom(visible) }
            return
        }
        if CommandLine.arguments.contains("--space") {
            Task { await checkFullScreen(screen) }
            return
        }
        for number in 1...12 {
            let frame = NSRect(x: visible.midX - 240 + CGFloat(number % 4) * 40,
                               y: visible.midY - 150 + CGFloat(number / 4) * 45,
                               width: 320, height: 170)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "QA \(number)"
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.backgroundColor = [.systemMint, .systemOrange, .systemBlue][(number - 1) % 3]
            let label = NSTextField(labelWithString: window.title)
            label.frame = NSRect(x: 0, y: 62, width: 320, height: 46)
            label.alignment = .center
            label.textColor = .black
            label.font = .systemFont(ofSize: 26, weight: .bold)
            window.contentView?.addSubview(label)
            samples.append(window)
            window.orderFrontRegardless()
            if number == 9 { window.miniaturize(nil) }
        }
        log("Arrange QA 1, QA 2, QA 3 and QA 12 in slots 1, 2, 3 and 12.")
        log("Hold Command throughout. Press 1, wait two seconds, then press 2 and 3. Quit with Control-C in Terminal.")
        Task {
            for _ in 0..<1200 {
                let state = samples.map { window in
                    if window.isMiniaturized { return "M" }
                    if !window.isOnActiveSpace { return "-" }
                    return window.isVisible ? "V" : "X"
                }.joined()
                if lastState != state {
                    log("QA 1–12 (visible V, minimized M, other Space -, closed X) \(state)")
                    lastState = state
                }
                if !NSEvent.modifierFlags.contains(.command) { heldSequence = [] }
                try? await Task.sleep(for: .milliseconds(500))
            }
            NSApp.terminate(nil)
        }
    }

    // Simulate an app completing title-bar zoom after accepting the first AX resize.
    private func checkZoom(_ visible: CGRect) async {
        let window = NSWindow(contentRect: visible.insetBy(dx: 160, dy: 120),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.title = "Zoom recovery QA"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try? await Task.sleep(for: .milliseconds(500))
        func waitForFit(_ frame: CGRect) async -> CGRect {
            for _ in 0..<400 {
                try? await Task.sleep(for: .milliseconds(10))
                if window.frame.height <= frame.height - 24 { return window.frame }
            }
            log("No fit for \(frame), actual \(window.frame), key = \(window.isKeyWindow)")
            exit(2)
        }
        // Different widths exercise independent fits without changing display settings.
        for overwrites in 1...2 {
            let frame = visible.insetBy(dx: CGFloat(overwrites - 1) * 40, dy: 0)
            window.setFrame(frame, display: true)
            let corrected = await waitForFit(frame)
            for _ in 0..<overwrites {
                window.setFrame(frame, display: true)
                let recovered = await waitForFit(frame)
                guard recovered == corrected else { exit(1) }
            }
            log("Recovered after \(overwrites) overwrites: \(frame.height) → \(corrected.height)")
        }

        window.setFrame(visible, display: true)
        let initial = await waitForFit(visible)
        try? await Task.sleep(for: .milliseconds(320))
        window.setFrame(visible, display: true)
        guard await waitForFit(visible) == initial else { exit(1) }
        log("Recovered after a delayed overwrite")

        let manual = visible.insetBy(dx: 120, dy: 140)
        window.setFrame(visible, display: true)
        _ = await waitForFit(visible)
        window.setFrame(manual, display: true)
        try? await Task.sleep(for: .seconds(1))
        guard window.frame == manual else { log("Manual resize overwritten"); exit(1) }
        log("Manual resize preserved")

        window.setFrame(visible, display: true)
        _ = await waitForFit(visible)
        var attempts = 1
        window.setFrame(visible, display: true)
        for _ in 0..<180 {
            try? await Task.sleep(for: .milliseconds(10))
            if window.frame.height < visible.height {
                attempts += 1
                window.setFrame(visible, display: true)
            }
        }
        log("Repeated refusal: \(attempts) resize attempts")
        guard window.isKeyWindow, attempts == 3 else { exit(1) }
        passed = true
        NSApp.terminate(nil)
    }

    private func checkFullScreen(_ screen: NSScreen) async {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "io.taskbar.app")
        guard apps.count == 1, let pid = apps.first?.processIdentifier, NSScreen.screens.count == 1 else {
            log("This check requires one display and one running Taskbar.")
            exit(2)
        }
        func barHeights() -> [CGFloat] {
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            return list.filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid }
                .compactMap { $0[kCGWindowBounds as String] as? NSDictionary }
                .compactMap { CGRect(dictionaryRepresentation: $0)?.height }
                .filter { $0 == 28 || $0 == 32 }.sorted()
        }
        let usable = screen.visibleFrame
        let expected = NSRect(x: usable.minX, y: usable.minY + 32, width: usable.width, height: usable.height - 32)
        let desktop = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 360, height: 200),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        desktop.title = "Desktop QA"
        desktop.orderFrontRegardless()
        let window = NSWindow(contentRect: NSRect(x: 230, y: 210, width: 440, height: 300),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.title = "Full screen QA"
        window.backgroundColor = .darkGray
        window.collectionBehavior = [.fullScreenPrimary]
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(1))
        window.setFrame(usable, display: true)
        try? await Task.sleep(for: .seconds(2))
        let filled = window.frame == expected && barHeights() == [28, 32]
        log("Filled frame \(window.frame), expected \(expected)")
        window.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(3))
        let separate = window.styleMask.contains(.fullScreen) && !desktop.isOnActiveSpace
            && barHeights().isEmpty && window.frame.height >= usable.height
        log("Full-screen Space without Taskbar: \(separate)")
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        try? await Task.sleep(for: .seconds(3))
        let returned = !window.styleMask.contains(.fullScreen) && desktop.isOnActiveSpace
            && window.frame == expected && barHeights() == [28, 32]
        log("Desktop and window restored: \(returned)")
        exit(filled && separate && returned ? 0 : 1)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let held = NSEvent.modifierFlags.contains(.command)
        log("\(window.title) focused, Command held = \(held)")
        guard held else { heldSequence = []; return }
        let now = ProcessInfo.processInfo.systemUptime
        if window.title == "QA 1" {
            firstPress = now
            heldSequence = []
        }
        heldSequence.append(window.title)
        if heldSequence == ["QA 1", "QA 12"], now - (firstPress ?? now) < 1.5 {
            heldSequence = []
        }
        if heldSequence == ["QA 1", "QA 12", "QA 3"] {
            passed = true
            log("Observed progressive focus with a pause before the second window.")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !passed { log("Progressive focus sequence not observed.") }
    }

    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}
