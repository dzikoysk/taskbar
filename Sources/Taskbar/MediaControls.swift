import AppKit
import SwiftUI

struct MediaControls: View {
    @Environment(\.shelfPalette) private var palette
    enum Destination {
        case desktop(pid_t, MediaTarget)
        case provider((ProviderTrack.Control) -> Void)
    }

    let destination: Destination
    var metrics: ShelfMetrics?
    var compact = false
    var playing: Bool?
    var supported: Set<ProviderTrack.Control> = [.previous, .playPause, .next]
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: metrics == nil ? 5 : 0) {
                if supported.contains(.previous) {
                    control(.previous, "backward.end.fill", "Previous Track")
                }
                if supported.contains(.playPause) {
                    control(.playPause, playing.map { $0 ? "pause.fill" : "play.fill" } ?? "playpause.fill", "Play or Pause")
                }
                if supported.contains(.next) {
                    control(.next, "forward.end.fill", "Next Track")
                }
            }
            .disabled(sending)
            if let error, metrics == nil {
                Text(error).font(.caption2).foregroundStyle(palette.warning).lineLimit(1)
            }
        }
        .frame(maxWidth: metrics == nil ? .infinity : nil)
    }

    private func control(_ action: ProviderTrack.Control, _ icon: String, _ label: String) -> some View {
        Button {
            switch destination {
            case .provider(let perform):
                perform(action)
            case let .desktop(pid, target):
                sending = true
                error = nil
                Task {
                    error = await Task.detached(priority: .userInitiated) { target.send(action, to: pid) }.value
                    sending = false
                }
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: metrics?.points(compact ? 9 : 11) ?? 12, weight: .semibold))
                .frame(width: metrics?.points(23) ?? 32, height: compact ? (metrics?.buttonHeight ?? 24) / 2 : metrics?.buttonHeight ?? 24)
                .foregroundStyle(error == nil ? palette.foreground : palette.warning)
        }
        .buttonStyle(ShelfButtonStyle())
        .accessibilityLabel(label)
        .help(error ?? label)
    }
}

private extension MediaTarget {
    func send(_ command: ProviderTrack.Control, to pid: pid_t) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundleID,
              let eventClass = self.code else { return "Player is no longer running." }
        let name = app.localizedName ?? bundleID
        let eventID: AEEventID
        switch command {
        case .previous: eventID = 0x50726576 // Prev
        case .playPause: eventID = 0x506C5073 // PlPs
        case .next: eventID = 0x4E657874 // Next
        case .open: return nil
        }
        let event = NSAppleEventDescriptor(
            eventClass: eventClass,
            eventID: eventID,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: Int16(kAutoGenerateReturnID),
            transactionID: Int32(kAnyTransactionID)
        )
        let code: Int
        do {
            let reply = try event.sendEvent(options: .defaultOptions, timeout: 15)
            code = Int(reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0)
        } catch {
            code = (error as NSError).code
        }
        if code == 0 { return nil }
        if code == errAEEventNotPermitted { return "Allow Taskbar to control \(name) in Automation." }
        return "\(name) did not accept the playback command."
    }
}

private func currentArtworkURL(pid: pid_t, host: String) -> URL? {
    typealias Descriptor = NSAppleEventDescriptor
    func property(_ code: OSType, of parent: Descriptor) -> Descriptor? {
        let spec = Descriptor.record()
        spec.setDescriptor(Descriptor(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
        spec.setDescriptor(Descriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        spec.setDescriptor(Descriptor(typeCode: code), forKeyword: AEKeyword(keyAEKeyData))
        spec.setDescriptor(parent, forKeyword: AEKeyword(keyAEContainer))
        return spec.coerce(toDescriptorType: typeObjectSpecifier)
    }
    guard let track = property(0x7054726B, of: .null()), // pTrk
          let artwork = property(0x6155726C, of: track) else { return nil } // aUrl
    let event = Descriptor(eventClass: kAECoreSuite, eventID: kAEGetData,
                           targetDescriptor: Descriptor(processIdentifier: pid),
                           returnID: Int16(kAutoGenerateReturnID), transactionID: Int32(kAnyTransactionID))
    event.setParam(artwork, forKeyword: keyDirectObject)
    guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1.5),
          let value = reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
          let url = ProviderTrack.validatedArtworkURL(value),
          url.host?.lowercased() == host else { return nil }
    return url
}

private struct PlayerArtwork: View {
    enum Source: Hashable {
        case url(URL)
        case desktop(pid_t, host: String, title: String?, artist: String?)

        init?(_ session: MediaSession, app: NSRunningApplication?) {
            if let url = session.track.artworkURL {
                self = .url(url)
            } else if let app, let host = session.target?.artworkHost {
                self = .desktop(app.processIdentifier, host: host, title: session.track.title, artist: session.track.artist)
            } else {
                return nil
            }
        }
    }

    let source: Source
    let monochrome: Bool
    @State private var image: CGImage?
    @State private var grayscale: CGImage?

    private static func grayImage(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    var body: some View {
        ZStack {
            if let image = monochrome ? grayscale : image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }
        }
        // Preserve the last frame during a track change. Switching providers resets the view.
        .task(id: source) {
            let result = await Self.thumbnail(source)
            guard !Task.isCancelled else { return }
            image = result
            grayscale = result.flatMap(Self.grayImage)
        }
    }

    @concurrent private static func thumbnail(_ source: Source) async -> CGImage? {
        let url: URL
        switch source {
        case .url(let direct): url = direct
        case .desktop(let pid, let host, _, _):
            guard let current = currentArtworkURL(pid: pid, host: host) else { return nil }
            url = current
        }
        guard !Task.isCancelled else { return nil }
        guard let response = try? ExtensionHTTP.fetch(url, options: ExtensionHTTPOptions(timeout: 4)),
              response.status == 200,
              let source = CGImageSourceCreateWithData(response.data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.jpeg", "public.png"].contains(type)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96
        ] as CFDictionary)
    }
}

struct MediaPlayerButton: View {
    @Environment(\.shelfPalette) private var palette
    let sessions: [MediaSession]
    let metrics: ShelfMetrics
    let style: PlayerStyle
    @State private var hovered = false
    @Binding var selectedID: String?
    let toggle: (NSRunningApplication) -> Void
    let logo: (NSRunningApplication) -> TrayLogo?
    let perform: (String, String) -> Void

    var body: some View {
        if let session = sessions.first(where: { $0.id == selectedID }) ?? sessions.first {
            let app = session.target.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).first }
            let canOpen = session.track.controls?.contains(.open) == true && (session.target == nil || app != nil)
            let details = [session.track.artist, session.track.title, session.name].compactMap { $0 }.joined(separator: " · ")
            HStack(spacing: 0) {
                player(session, app)
                if sessions.count > 1 { sourcePicker }
            }
            .frame(minHeight: metrics.height)
            .background {
                if canOpen {
                    Button { open(session, app) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(ShelfButtonStyle(groupHovered: hovered))
                    .accessibilityLabel(details)
                }
            }
            .onHover { hovered = $0 }
            .help(details)
        }
    }

    private var iconWidth: CGFloat { metrics.points(24) }
    private var titlePadding: CGFloat { metrics.points(3) }

    private func player(_ session: MediaSession, _ app: NSRunningApplication?) -> some View {
        let stacked = style.showTitle && style.hasButtons(session.track) && [.above, .below].contains(style.position)
        let attached = style.iconBesideTitle
        let controlsFirst = style.position == .right
        // Center stacked controls on the text while reserving the group's full width in the tray.
        let width = stacked && attached ? style.width.map { $0 + iconWidth + 2 * titlePadding } : nil
        return HStack(spacing: 0) {
            if attached && controlsFirst { buttons(session, app, false) }
            if !style.iconLast { icon(session, app) }
            if stacked {
                VStack(spacing: 0) {
                    if style.position == .above { title(session, true) }
                    buttons(session, app, true)
                    if style.position == .below { title(session, true) }
                }
                .fixedSize(horizontal: attached, vertical: false)
                // Full-height hit targets would double the stack.
                .environment(\.shelfButtonMetrics, nil)
                .offset(y: metrics.centerOffset)
            } else {
                if !attached && controlsFirst { buttons(session, app, false) }
                title(session, false)
                if !attached && !controlsFirst { buttons(session, app, false) }
            }
            if style.iconLast { icon(session, app) }
            if attached && !stacked && !controlsFirst { buttons(session, app, false) }
        }
        .frame(minWidth: width)
    }

    private func open(_ session: MediaSession, _ app: NSRunningApplication?) {
        if let app { toggle(app) }
        else { perform(session.id, "open") }
    }

    @ViewBuilder private func icon(_ session: MediaSession, _ app: NSRunningApplication?) -> some View {
        if style.showIcon || (!style.showTitle && !style.hasButtons(session.track)) {
            Group {
                if let app, let logo = logo(app) {
                    logo.frame(width: metrics.points(14), height: metrics.points(14))
                } else if let icon = app?.icon {
                    Image(nsImage: icon).resizable().frame(width: metrics.points(16), height: metrics.points(16))
                } else {
                    Image(systemName: "music.note").font(.system(size: metrics.points(12)))
                }
            }
            .overlay {
                if style.showIcon && style.cover, let source = PlayerArtwork.Source(session, app: app) {
                    let size = min(metrics.buttonHeight, metrics.points(22))
                    PlayerArtwork(source: source, monochrome: style.monochrome)
                        .id(session.id).frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }
            .frame(width: iconWidth, height: metrics.buttonHeight)
            .offset(y: metrics.centerOffset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func title(_ session: MediaSession, _ compact: Bool) -> some View {
        if style.showTitle {
            let alignment: Alignment = !compact && style.iconBesideTitle ? (style.iconLast ? .trailing : .leading) : .center
            Text(verbatim: session.label(order: style.text))
                .font(.system(size: metrics.points(compact ? 10 : 12)))
                .lineLimit(1)
                .frame(maxWidth: style.width ?? metrics.points(128), alignment: alignment)
                .frame(width: compact && style.iconBesideTitle ? nil : style.width, height: metrics.buttonHeight / (compact ? 2 : 1),
                       alignment: compact ? .center : .leading)
                .padding(.horizontal, titlePadding)
                .offset(y: compact ? 0 : metrics.centerOffset)
                .allowsHitTesting(false)
                .accessibilityHidden(session.track.controls?.contains(.open) == true)
        }
    }

    private func destination(_ session: MediaSession, _ app: NSRunningApplication?) -> MediaControls.Destination? {
        if let target = session.target {
            return app.map { .desktop($0.processIdentifier, target) }
        }
        return .provider { perform(session.id, $0.rawValue) }
    }

    private func buttons(_ session: MediaSession, _ app: NSRunningApplication?, _ compact: Bool) -> some View {
        HStack(spacing: 0) {
            if style.showPlayback, session.track.hasPlaybackControls, let controls = session.track.controls,
               let destination = destination(session, app) {
                MediaControls(destination: destination, metrics: metrics, compact: compact,
                              playing: session.track.playing, supported: controls)
            }
            ForEach(session.track.buttons ?? []) { action in
                Button { perform(session.id, "button:" + action.id) } label: {
                    let liked = style.accentLikes && session.id == SpotifyAccount.plugin && action.icon == "heart.fill"
                    Image(systemName: NSImage(systemSymbolName: action.icon, accessibilityDescription: nil) == nil ? "ellipsis" : action.icon)
                        .foregroundColor(liked ? palette.accent : nil)
                        .font(.system(size: metrics.points(compact ? 9 : 11)))
                        .frame(width: metrics.points(23), height: metrics.buttonHeight / (compact ? 2 : 1))
                }
                .buttonStyle(ShelfButtonStyle())
                .help(action.label)
                .accessibilityLabel(action.label)
            }
        }
        .id(session.id)
    }

    private var sourcePicker: some View {
        Menu {
            ForEach(sessions) { source in
                Button(source.name) { selectedID = source.id }
            }
            Divider()
            Button("Use priority order") { selectedID = nil }
        } label: {
            Image(systemName: "chevron.down").font(.caption2)
                .frame(width: metrics.points(18), height: metrics.buttonHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Choose audio source")
    }
}
