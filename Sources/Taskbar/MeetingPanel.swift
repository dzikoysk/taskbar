import SwiftUI

// Independent of the transient popup so focus changes and Escape never dismiss an alert.
final class MeetingPanel: NSPanel {
    let alertID: UUID

    init(alert: CalendarAgenda.Alert, open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
         dismiss: @escaping () -> Void) {
        alertID = alert.id
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .ignoresCycle, .fullScreenNone]
        let view = MeetingPrompt(event: alert.event, dismiss: dismiss, open: open)
            .padding(14).frame(width: 350).modifier(ShelfSurface(cornerRadius: 16))
        let host = NSHostingView(rootView: view)
        setContentSize(host.fittingSize)
        contentView = host
    }

    func attach(to shelf: CGRect, in usable: CGRect, leading: Bool, avoiding other: CGRect?) {
        let y = BarLayout.popupY(for: shelf, in: usable, height: frame.height)
        var x = leading ? shelf.minX : shelf.maxX - frame.width
        if let other, other.intersects(CGRect(x: x, y: y, width: frame.width, height: frame.height)) {
            x = leading ? other.maxX + 8 : other.minX - frame.width - 8
        }
        setFrameOrigin(CGPoint(x: max(usable.minX, min(x, usable.maxX - frame.width)), y: y))
        orderFrontRegardless()
    }

    override func cancelOperation(_ sender: Any?) {}
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct MeetingPrompt: View {
    @Environment(\.shelfPalette) private var palette
    let event: AgendaEvent
    let dismiss: () -> Void
    let open: (URL) -> Bool
    var close: (() -> Void)?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(event.color).frame(width: 9, height: 9)
                Text(event.start, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if failed {
                    Text("Couldn’t open link").font(.caption)
                } else if let host = event.meeting?.host {
                    Text(host).font(.caption).lineLimit(1)
                }
            }
            Text(event.title).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .help(event.title)
            Divider()
            HStack {
                if close != nil {
                    Button("Skip reminder", action: dismiss)
                        .help("Hide this badge and skip this event’s popup in Taskbar. Your RSVP stays unchanged.")
                }
                Spacer()
                Button("Close", action: close ?? dismiss)
                if let url = event.joinLink(at: .now) {
                    Button("Join") {
                        guard event.joinLink(at: .now) != nil else { dismiss(); return }
                        if open(url) { dismiss() } else { failed = true }
                    }
                }
            }
            .tint(palette.foreground)
        }
    }
}
