import FilesTerminal
import SwiftUI

struct TerminalPanel: View {
    let session: TerminalSession
    let active: Bool
    let activate: () -> Void
    let restart: () -> Void
    @Environment(\.shelfPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            TerminalSurface(session: session, palette: palette, focusOnAttach: active)
                .padding(6)
            if session.ended {
                HStack {
                    Text("Session ended").foregroundStyle(.secondary)
                    Spacer()
                    Button("New Terminal", action: restart)
                }.padding(8)
            }
        }
        .frame(minHeight: 125, idealHeight: 210)
        .background(palette.background)
        .onChange(of: session.hasFocus) { if session.hasFocus { activate() } }
    }
}

private struct TerminalSurface: NSViewRepresentable {
    let session: TerminalSession
    let palette: ShelfPalette
    let focusOnAttach: Bool

    private final class Host: NSView {
        weak var initialResponder: NSView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let initialResponder else { return }
            DispatchQueue.main.async { [weak window, weak initialResponder] in
                guard let window, let initialResponder, initialResponder.window === window else { return }
                window.makeFirstResponder(initialResponder)
            }
        }
    }

    func makeNSView(context: Context) -> NSView {
        // SwiftUI can replace the split view on tab changes. Keep the PTY and
        // its scrollback on the pane, and only replace the mounting view.
        let host = Host(frame: session.view.frame)
        if focusOnAttach { host.initialResponder = session.view }
        session.view.autoresizingMask = [.width, .height]
        host.addSubview(session.view)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        session.setColors(background: NSColor(palette.background), foreground: NSColor(palette.foreground),
                          accent: NSColor(palette.symbol), dark: palette.scheme == .dark)
    }
}
