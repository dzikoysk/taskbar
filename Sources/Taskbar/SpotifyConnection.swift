import AuthenticationServices
import SwiftUI

@MainActor
final class SpotifyLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var session: ASWebAuthenticationSession?

    init(window: NSWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    // Safari can deliver the callback on its XPC queue. Only the UI completion is main-actor isolated.
    nonisolated static func callback(_ completion: @escaping @MainActor @Sendable (URL?) -> Void)
        -> @Sendable (URL?, Error?) -> Void {
        { url, _ in Task { @MainActor in completion(url) } }
    }

    func start(_ request: SpotifyAuthorization, completion: @escaping @MainActor @Sendable (URL?) -> Void) -> Bool {
        let session = ASWebAuthenticationSession(url: request.url, callback: .customScheme(SpotifyAuthorization.scheme),
                                                completionHandler: Self.callback(completion))
        session.presentationContextProvider = self
        self.session = session
        return session.start()
    }

    func cancel() { session?.cancel() }
}

struct SpotifyLikes: View {
    @ObservedObject var store: ExtensionStore
    @AppStorage("spotifyAccentLikes") private var accentLikes = false

    var body: some View {
        Toggle("Show Spotify likes", isOn: $store.spotifyLikes)
            .help("Show the heart and check Liked Songs when Spotify is connected.")
            .gridCellColumns(2)
        Toggle("Accent liked songs", isOn: $accentLikes)
            .disabled(!store.spotifyLikes)
            .help("Use the Taskbar accent color for the filled heart.")
    }
}

struct SpotifyConnection: View {
    @ObservedObject var store: ExtensionStore
    let enabled: Bool
    @State private var clientID = ""
    @State private var connection: SpotifyAccount.Connection?
    @State private var login: SpotifyLogin?
    @State private var busy = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let connection {
                HStack {
                    Label("Spotify library connected", systemImage: "checkmark.circle.fill")
                    Spacer()
                    if login != nil {
                        Button("Cancel", action: cancel)
                    } else {
                        if !connection.canRead, connection.clientID != nil {
                            Button("Reconnect Spotify", action: connect).disabled(!enabled)
                        }
                        Button("Disconnect") { update(nil) }
                    }
                }
                HStack(spacing: 18) { SpotifyLikes(store: store) }
                if store.spotifyLikes && !connection.canRead {
                    Text(connection.clientID == nil
                         ? "Disconnect and sign in to show which songs are already liked."
                         : "Reconnect to let Taskbar check whether the current song is in Liked Songs.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Connect to check, add or remove songs in Liked Songs. Playback works without signing in.")
                HStack {
                    Link("Spotify Developer Dashboard", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                }
                HStack {
                    Text("Redirect URI")
                    Text(SpotifyAuthorization.redirect).monospaced().textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SpotifyAuthorization.redirect, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy redirect URI").accessibilityLabel("Copy redirect URI")
                }
                Text("Create a personal Web API app with Spotify Premium. Use its Client ID only.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Spotify Client ID", text: $clientID)
                        .disabled(login != nil)
                    if login != nil {
                        Button("Cancel", action: cancel)
                    } else {
                        Button("Connect Spotify", action: connect)
                            .disabled(!enabled || clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .task {
            do { connection = try await SpotifyAccount.shared.status() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
        .onDisappear(perform: cancel)
        .onChange(of: enabled) { if !enabled { cancel() } }
    }

    private func cancel() {
        login?.cancel()
        login = nil
    }

    private func connect() {
        let id = connection?.clientID ?? clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.utf8.count == 32, id.allSatisfy(\.isHexDigit) else {
            error = "Copy the 32-character Client ID from your Spotify app settings."
            return
        }
        guard let window = NSApp.keyWindow else {
            error = "Bring Taskbar Settings to the front and try again."
            return
        }
        error = nil
        let request = SpotifyAuthorization(clientID: id)
        let flow = SpotifyLogin(window: window)
        login = flow
        let started = flow.start(request) { [weak flow] url in
            guard let flow, login === flow else { return }
            login = nil
            if let url { update((request, url)) }
        }
        if !started {
            login = nil
            error = "Couldn’t open Spotify sign-in. Please try again."
        }
    }

    private func update(_ authorization: (SpotifyAuthorization, URL)?) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if let (request, callback) = authorization {
                    try await SpotifyAccount.shared.connect(request, callback: callback)
                } else {
                    try await SpotifyAccount.shared.disconnect()
                }
                connection = try await SpotifyAccount.shared.status()
                store.refresh(SpotifyAccount.plugin)
            } catch { self.error = error.localizedDescription }
        }
    }
}
