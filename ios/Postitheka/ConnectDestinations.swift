import AuthenticationServices
import PostithekaKit
import SwiftUI

/// Every way to connect a destination: the OAuth platforms the server offers, then a Discord
/// webhook. Accounts and the first run (ONB-001) list the same rows; each screen keeps its own
/// state and shows the outcome its own way.
struct ConnectDestinations: View {
    @Environment(AppModel.self) private var model
    let opening: Platform?
    @Binding var connectingDiscord: Bool
    let connect: (Platform) async -> Void

    var body: some View {
        Section {
            ForEach(model.platforms.filter { $0.connect == .oauth }, id: \.platform) { info in
                Button(opening == info.platform ? "Opening…" : "Connect \(info.platform.displayName)") {
                    Task { await connect(info.platform) }
                }
                .disabled(opening != nil)
            }
            Button("Connect a Discord channel") { connectingDiscord = true }
        } footer: {
            if model.platforms.contains(where: { $0.connect == .oauth }) {
                Text("You sign in on the platform’s own page; Postitheka never sees your password.")
            }
        }
        .brandRow()
    }
}

extension AppModel {
    /// An OAuth connect with the platform's page in the screen's web authentication session.
    func connect(_ platform: Platform, in session: WebAuthenticationSession) async -> ConnectOutcome? {
        await connect(platform) { url in
            // Closing the page throws canceledLogin: the user changed their
            // mind, which needs no message.
            try? await session.authenticate(using: url, callbackURLScheme: connectCallbackScheme)
        }
    }
}

/// A Discord channel, by its webhook URL. Presented by Accounts and the first run.
struct ConnectDiscordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var webhookURL = ""
    @State private var name = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://discord.com/api/webhooks/…", text: $webhookURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Webhook URL")
                } footer: {
                    Text("In Discord: channel settings, Integrations, Webhooks, New Webhook, Copy Webhook URL.")
                }
                .brandRow()
                Section("Name (optional)") {
                    TextField("#announcements", text: $name)
                }
                .brandRow()
                if let error {
                    Section { Text(error).foregroundStyle(.red) }.brandRow()
                }
            }
            .brandBackdrop()
            .navigationTitle("Connect Discord")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        Task {
                            busy = true
                            error = await model.connectDiscord(webhookURL: webhookURL, name: name)
                            busy = false
                            if error == nil { dismiss() }
                        }
                    }
                    .disabled(webhookURL.isEmpty || busy)
                }
            }
        }
    }
}
