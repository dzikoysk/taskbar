import AppKit
import Observation
import SwiftTerm

// LocalProcessTerminalView normally offers the system pasteboard to OSC 52.
// Route only input and resize events. Explicit Copy and Paste still use AppKit.
@MainActor
private final class TerminalIO: TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        (source as? LocalProcessTerminalView)?.send(source: source, data: data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        (source as? LocalProcessTerminalView)?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private final class ShellView: LocalProcessTerminalView {
    weak var owner: TerminalSession?

    override var hasFocus: Bool {
        didSet {
            Task { @MainActor [weak self] in
                guard let self else { return }
                owner?.hasFocus = window?.firstResponder === self
            }
        }
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        owner?.ended = true
    }

    override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        super.processFailedToStart(source, error: error)
        owner?.ended = true
    }
}

@MainActor @Observable
public final class TerminalSession {
    private let io = TerminalIO()
    private let shell: ShellView
    public var view: NSView { shell }
    public fileprivate(set) var hasFocus = false
    public fileprivate(set) var ended = false
    public var running: Bool { shell.process.running }

    public init(directory: URL, executable: String = "/bin/zsh", arguments: [String] = ["-l"]) {
        shell = ShellView(frame: NSRect(x: 0, y: 0, width: 640, height: 190))
        shell.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        shell.optionAsMetaKey = false
        shell.terminalDelegate = io
        shell.owner = self
        var env = Terminal.getEnvironmentVariables()
        let home = URL.homeDirectory.path
        env.append("PATH=\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        env.append("SHELL=\(executable)")
        env.append("TERM_PROGRAM=SwiftTerm")
        env.append("CLICOLOR=1")
        // SwiftTerm's forkpty helper continues after a failed chdir. Refuse to
        // start in an unexpected folder, even when it disappears during launch.
        let launch = #"cd -- "$1" || exit 1; shift; exec "$@""#
        shell.startProcess(executable: "/bin/sh", args: ["-c", launch, "Files", directory.path, executable] + arguments,
                           environment: env)
    }

    private var appliedColors: [NSColor] = []

    public func setColors(background: NSColor, foreground: NSColor, accent: NSColor, dark: Bool) {
        let colors = [background, foreground, accent]
        guard appliedColors != colors else { return }
        appliedColors = colors
        shell.nativeBackgroundColor = background
        shell.nativeForegroundColor = foreground.blended(withFraction: 0.10, of: background) ?? foreground
        shell.caretColor = accent
        shell.selectedTextBackgroundColor = background.blended(withFraction: 0.30, of: accent) ?? background
        shell.selectedTextForegroundColor = foreground

        // Keep the 16 standard ANSI roles recognizable. Programs supplying
        // their own RGB values retain those colors.
        let ansi = dark
            ? [0x30333c, 0xee919b, 0x98cca2, 0xe7c98b, 0x93bafa, 0xc3a3ec, 0x86cbd1, 0xd5d8e1,
               0x9095a4, 0xffafb8, 0xb5e7b6, 0xf6dfa9, 0xb2d0ff, 0xd7bffb, 0xa2e2e4, 0xf4f5f8]
            : [0x252731, 0xa1374e, 0x266c45, 0x825a13, 0x335da2, 0x784694, 0x11666e, 0xc5c8d0,
               0x636877, 0xb83f53, 0x337851, 0x94661c, 0x4269b7, 0x8955a5, 0x24767e, 0xf7f8fb]
        let tint = accent.usingColorSpace(.sRGB) ?? foreground
        shell.installColors(ansi.map { rgb in
            func channel(_ shift: Int, _ value: CGFloat) -> UInt16 {
                let mixed = CGFloat((rgb >> shift) & 255) * 0.93 + value * 255 * 0.07
                return UInt16(clamping: Int(mixed.rounded()))
            }
            return SwiftTerm.Color(red8: channel(16, tint.redComponent), green8: channel(8, tint.greenComponent),
                                   blue8: channel(0, tint.blueComponent))
        })
    }

    public private(set) static var closing = 0

    // A pipeline can outlive its first process. Check session membership again
    // before each signal so a reused process group cannot be targeted by ID alone.
    private static func ownsGroup(_ group: pid_t, session: pid_t) -> Bool {
        guard group > 1, session > 1, group != session else { return false }
        if getsid(group) == session { return true }
        var member: pid_t = 0
        let size = Int32(MemoryLayout<pid_t>.stride)
        return proc_listpgrppids(group, &member, size) > 0 &&
            member > 1 && getpgid(member) == group && getsid(member) == session
    }

    private var stopping = false
    public func stop() {
        guard running, !stopping else { return }
        stopping = true
        let pid = shell.process.shellPid
        var foreground: pid_t = -1
        if case .success(let fd?) = shell.process.duplicatePrimaryDescriptor() {
            foreground = tcgetpgrp(fd)
            close(fd)
        }
        let group = Self.ownsGroup(foreground, session: pid)
        if group { kill(-foreground, SIGHUP) }
        if pid > 1 && getsid(pid) == pid { kill(pid, SIGHUP) }
        shell.terminate()
        Self.closing += 1
        Task {
            defer { Self.closing -= 1 }
            for _ in 0..<20 {
                if !running && (!group || !Self.ownsGroup(foreground, session: pid)) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if group && Self.ownsGroup(foreground, session: pid) { kill(-foreground, SIGKILL) }
            if running && pid > 1 && getsid(pid) == pid { kill(pid, SIGKILL) }
        }
    }
}
