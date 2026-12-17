import SwiftUI
import UniformTypeIdentifiers

// Only look for static menu-bar artwork. State icons (connected, muted,
// unread, etc.) could report a status Taskbar doesn't know about.
actor TrayIconLoader {
    static let shared = TrayIconLoader()
    private var cache: [URL: (app: ShelfApp, data: Data?)] = [:]
    private static let logos = [
        "com.openai.codex": "codex",
        "com.hnc.Discord": "discord", "com.spotify.client": "spotify",
        "com.brave.Browser": "brave", "com.google.Chrome": "googlechrome",
        "org.mozilla.firefox": "firefox", "org.openvpn.client.app": "openvpn",
        "dev.warp.Warp-Stable": "warp", "com.jetbrains.intellij": "intellijidea",
        "ru.keepcoder.Telegram": "telegram", "org.telegram.desktop": "telegram",
        "org.whispersystems.signal-desktop": "signal", "net.whatsapp.WhatsApp": "whatsapp",
        "md.obsidian": "obsidian", "com.github.GitHubClient": "github",
        "us.zoom.xos": "zoom", "com.postmanlabs.mac": "postman", "notion.id": "notion",
        "com.docker.docker": "docker", "com.anthropic.claudefordesktop": "claude",
        "com.figma.Desktop": "figma", "ch.protonvpn.mac": "protonvpn",
        "com.valvesoftware.steam": "steam", "company.thebrowser.Browser": "arc",
        "com.apple.Safari": "safari", "org.mozilla.thunderbird": "thunderbird",
        "com.bitwarden.desktop": "bitwarden", "com.1password.1password": "1password"
    ]

    func artwork(for app: ShelfApp) -> Data? {
        if let cached = cache[app.url], cached.app == app { return cached.data }
        let data = template(in: app) ?? Self.logos[app.id].flatMap { slug in
            let folder = ExtensionResources.directory.deletingLastPathComponent().appending(path: "TrayIcons")
            return try? Data(contentsOf: folder.appending(path: slug + ".svg"))
        }
        cache[app.url] = (app, data)
        return data
    }

    private func template(in app: ShelfApp) -> Data? {
        let root = app.url.appending(path: "Contents/Resources").resolvingSymlinksInPath()
        guard root.path.hasPrefix(app.url.resolvingSymlinksInPath().path + "/") else { return nil }
        let names = ["trayicon", "tray", "menubaricon", "menubar", "macosmenubaricon",
                     "statusbaricon", "statusicon", app.url.deletingPathExtension().lastPathComponent.lowercased()]
        for subpath in ["", "app.asar.unpacked", "app.asar.unpacked/dist/resources",
                        "app-arm64.asar.unpacked/dist/resources"] {
            let directory = root.appending(path: subpath).resolvingSymlinksInPath()
            guard directory.path == root.path || directory.path.hasPrefix(root.path + "/"),
                  let files = try? FileManager.default.contentsOfDirectory(at: directory,
                      includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            let candidates = files.filter { file in
                let stem = file.deletingPathExtension().lastPathComponent.lowercased()
                    .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
                    .components(separatedBy: "@").first ?? ""
                return file.pathExtension.lowercased() == "png" && names.contains { stem == $0 + "template" }
            }
            for file in candidates.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                guard file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                      let data = try? Self.read(file), Self.validPNG(data) else { continue }
                return data
            }
        }
        return nil
    }

    // Check decoded size too: a small compressed PNG can expand to gigabytes.
    static func validPNG(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              info[kCGImagePropertyHasAlpha] as? Bool == true else { return false }
        return (1...4096).contains(width) && (1...4096).contains(height)
    }

    static func read(_ file: URL) throws -> Data {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 4 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try Data(contentsOf: file)
    }
}

struct TrayLogo: View {
    let app: ShelfApp
    let custom: Data?
    @Environment(\.shelfPalette) private var palette
    @State private var image: NSImage?

    private static let symbols = [
        "com.apple.finder": "face.smiling", "com.apple.systempreferences": "gearshape.fill",
        "com.apple.Terminal": "terminal.fill", "com.apple.mail": "envelope.fill",
        "com.apple.iCal": "calendar", "com.apple.Music": "music.note",
        "com.apple.ActivityMonitor": "waveform.path.ecg", "com.apple.MobileSMS": "message.fill",
        "com.microsoft.VSCode": "chevron.left.forwardslash.chevron.right"
    ]

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            } else if let symbol = Self.symbols[app.id] {
                Image(systemName: symbol).resizable().scaledToFit()
            } else {
                Text(String(app.name.prefix(1)).uppercased()).font(.headline.bold())
            }
        }
        .foregroundStyle(palette.foreground)
        .task(id: Request(app: app, custom: custom)) {
            let data: Data?
            if let custom { data = custom } else { data = await TrayIconLoader.shared.artwork(for: app) }
            guard !Task.isCancelled else { return }
            image = data.flatMap(NSImage.init(data:))
        }
    }

    private struct Request: Equatable {
        let app: ShelfApp
        let custom: Data?
    }
}

struct TrayLogoActions: View {
    let app: ShelfApp
    @ObservedObject var catalog: AppCatalog

    var body: some View {
        Button("Choose Tray Logo…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.png, .svg]
            panel.message = "Choose a logo on a transparent background. Taskbar uses its shape and adapts the color to your theme."
            NSApp.activate()
            panel.begin { response in
                guard response == .OK, let file = panel.url else { return }
                do {
                    let png = try Self.importLogo(file)
                    catalog.setTrayLogo(png, for: app)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t import the tray logo"
                    alert.informativeText = "Choose a transparent PNG or SVG up to 4 MB."
                    alert.runModal()
                }
            }
        }
        if catalog.trayLogos[app.id] != nil {
            Button("Restore Automatic Tray Logo") { catalog.setTrayLogo(nil, for: app) }
        }
    }

    // Save a small local mask, never a path or a reference to the original file.
    static func importLogo(_ file: URL) throws -> Data {
        let data = try TrayIconLoader.read(file)
        let isSVG = file.pathExtension.lowercased() == "svg" && String(data: data, encoding: .utf8)?.contains("<svg") == true
        guard isSVG || TrayIconLoader.validPNG(data),
              let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
              image.size.width.isFinite, image.size.height.isFinite,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileReadCorruptFile) }
        let scale = 128 / max(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let bounds = CGRect(x: (128 - size.width) / 2, y: (128 - size.height) / 2,
                            width: size.width, height: size.height)
        image.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        guard let bytes = bitmap.bitmapData else { throw CocoaError(.fileReadCorruptFile) }
        var clear = false, ink = false
        for y in 0..<128 {
            for x in 0..<128 {
                let i = y * bitmap.bytesPerRow + x * 4
                if bytes[i + 3] == 0 && bounds.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) {
                    clear = true
                }
                ink = ink || bytes[i + 3] > 0
                bytes[i] = 0
                bytes[i + 1] = 0
                bytes[i + 2] = 0
            }
        }
        guard clear, ink, let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return png
    }
}
