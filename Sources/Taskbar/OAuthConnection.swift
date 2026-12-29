import AuthenticationServices
import SwiftUI

@MainActor
final class OAuthLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var session: ASWebAuthenticationSession?

    init(window: NSWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    // Safari can deliver the callback on its XPC queue. Only the UI completion is main-actor isolated.
    nonisolated static func callback(_ completion: @escaping @MainActor @Sendable (URL?) -> Void)
        -> @Sendable (URL?, Error?) -> Void {
        { url, _ in Task { @MainActor in completion(url) } }
    }

    func start(_ request: OAuthAuthorization, completion: @escaping @MainActor @Sendable (URL?) -> Void) -> Bool {
        let session = ASWebAuthenticationSession(url: request.url, callback: .customScheme(request.account.scheme),
                                                completionHandler: Self.callback(completion))
        session.presentationContextProvider = self
        self.session = session
        return session.start()
    }

    func cancel() { session?.cancel() }
}

struct OAuthConnection<Options: View>: View {
    let store: ExtensionStore
    let enabled: Bool
    let name: String
    let account: OAuthAccount
    @ViewBuilder let options: () -> Options
    @State private var clientID = ""
    @State private var connection: OAuthAccounts.Connection?
    @State private var login: OAuthLogin?
    @State private var busy = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sign in at \(account.provider.authorizationURL.host() ?? "") · API \(account.provider.apiHost)")
            Text("Token endpoint  \(account.provider.tokenURL.absoluteString)").textSelection(.enabled)
            if !account.provider.scopes.isEmpty {
                let scopes = connection?.scopes ?? account.provider.scopes
                Text((connection == nil ? "Requested scopes  " : "Granted scopes  ") + scopes.joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            if let connection {
                let missing = account.provider.scopes.filter { !connection.scopes.contains($0) }
                HStack {
                    Label("\(name) connected", systemImage: missing.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    Spacer()
                    if login != nil {
                        Button("Cancel", action: cancel)
                    } else {
                        if connection.clientID != nil {
                            Button("Reconnect \(name)", action: connect).disabled(!enabled)
                        }
                        Button("Disconnect") { update(nil) }
                    }
                }
                if !missing.isEmpty {
                    let action = connection.clientID == nil ? "Disconnect and sign in again" : "Reconnect"
                    Text("\(action) to grant missing access: " + missing.joined(separator: ", "))
                        .foregroundStyle(.orange)
                }
                options()
            } else {
                if let instructions = account.provider.instructions {
                    Text(instructions).foregroundStyle(.secondary)
                }
                if let dashboard = account.provider.dashboardURL {
                    Link("\(name) Developer Dashboard", destination: dashboard)
                }
                HStack {
                    Text("Redirect URI")
                    Text(account.redirect).monospaced().textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(account.redirect, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy redirect URI").accessibilityLabel("Copy redirect URI")
                }
                HStack {
                    if account.provider.clientID == nil {
                        TextField("Client ID", text: $clientID).disabled(login != nil)
                    }
                    if login != nil {
                        Button("Cancel", action: cancel)
                    } else {
                        Button("Connect \(name)", action: connect)
                            .disabled(!enabled || resolvedID.isEmpty)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .task {
            do { connection = try await OAuthAccounts.shared.status(account) }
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

    private var resolvedID: String {
        account.provider.clientID ?? connection?.clientID ?? clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func connect() {
        guard !resolvedID.isEmpty else { return }
        guard let window = NSApp.keyWindow else {
            error = "Bring Taskbar Settings to the front and try again."
            return
        }
        error = nil
        let request = OAuthAuthorization(account: account, clientID: resolvedID)
        let flow = OAuthLogin(window: window)
        login = flow
        let started = flow.start(request) { [weak flow] url in
            guard let flow, login === flow else { return }
            login = nil
            if let url { update((request, url)) }
        }
        if !started {
            login = nil
            error = "Couldn’t open sign-in. Please try again."
        }
    }

    private func update(_ authorization: (OAuthAuthorization, URL)?) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if let (request, callback) = authorization {
                    try await OAuthAccounts.shared.connect(request, callback: callback)
                } else {
                    try await OAuthAccounts.shared.disconnect(account)
                }
                connection = try await OAuthAccounts.shared.status(account)
                store.resetSession(account.id, preserving: account.provider.preserveState ?? [])
            } catch { self.error = error.localizedDescription }
        }
    }
}
