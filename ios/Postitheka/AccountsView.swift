import AuthenticationServices
import PostithekaKit
import SwiftUI

/// Connected destinations. Disconnecting keeps the history of what was sent.
struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var connecting = false
    @State private var opening: Platform?
    @State private var outcome: ConnectOutcome?
    @State private var labelling: Account?
    @State private var brandDraft = ""
    @State private var brandError: String?
    @State private var editingDefaults: BrandRecord?
    @State private var confirmingDeletion = false
    @State private var deleting = false
    @State private var deletionError: String?

    var body: some View {
        @Bindable var prompter = model.reviewPrompter
        NavigationStack {
            List {
                if let error = model.loadError {
                    Section { Text(error).foregroundStyle(.red) }.brandRow()
                }
                // A row, not an overlay: the connect buttons below would sit under it.
                if model.accounts.isEmpty && model.loadError == nil {
                    Section {
                        NoAccounts()
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                Section {
                    ForEach(model.accounts, id: \.id) { account in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(account.display_name)
                                Text(account.platform.displayName).font(.caption).foregroundStyle(.secondary)
                                if account.needsReconnect {
                                    Text(account.platform == .discord
                                        ? "The webhook no longer works. Connect the channel again, then disconnect this one."
                                        : "Access expired or was withdrawn. Swipe to reconnect.")
                                        .font(.caption).foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            if let brand = account.brand {
                                Text(brand).font(.caption).foregroundStyle(Color.accentColor)
                            }
                        }
                        .swipeActions {
                            Button("Disconnect", role: .destructive) {
                                Task { await model.disconnect(account) }
                            }
                            // Signing in again renews this same account, so its history stays.
                            if account.needsReconnect, model.platforms.contains(where: { $0.platform == account.platform && $0.connect == .oauth }) {
                                Button("Reconnect") {
                                    Task { await connect(account.platform) }
                                }
                                .tint(Brand.glow)
                            }
                            Button("Brand") {
                                brandDraft = account.brand ?? ""
                                brandError = nil
                                labelling = account
                            }
                            .tint(.accentColor)
                        }
                    }
                } footer: {
                    if !model.accounts.isEmpty {
                        Text("Swipe to disconnect or to set a brand. A brand groups the accounts of one product, so the composer can show them alone. Posts already sent stay in Sent.")
                    }
                }
                .brandRow()

                if let brandError {
                    Section { Text(brandError).foregroundStyle(.red) }.brandRow()
                }

                // BRAND-002: what a post written under each brand starts with.
                if !model.brands.isEmpty {
                    Section {
                        ForEach(model.brands, id: \.id) { brand in
                            Button { editingDefaults = brand } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(brand.name).foregroundStyle(Brand.cream)
                                    Text(brand.default_first_comment ?? "None")
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    } header: {
                        Text("First comment by brand")
                    } footer: {
                        Text("Filled in when you write under the brand. You can change it before you publish.")
                    }
                    .brandRow()
                }

                if let outcome {
                    Section {
                        switch outcome {
                        case .connected(let platform): Text("\(platform.displayName) connected.").foregroundStyle(Brand.glow)
                        case .failed(let message): Text(message).foregroundStyle(.red)
                        }
                    }
                    .brandRow()
                }

                ConnectDestinations(opening: opening, connectingDiscord: $connecting) { await connect($0) }

                // MCP-001: a settings row, nothing in onboarding (owner, 2026-12-17).
                Section {
                    NavigationLink {
                        ConnectView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Connect your AI assistant")
                                // What you get, not how. Generic: no assistant is named
                                // on iOS (App Store guidance, owner 2026-12-17).
                                Text("Ask your AI assistant about your posts, and have it draft new ones.")
                                    .font(.footnote)
                                    .foregroundStyle(Color.secondary)
                            }
                        } icon: {
                            Image(systemName: "key.horizontal")
                        }
                    }
                } footer: {
                    Text("Optional. You choose what it may do and can revoke it anytime.")
                }
                .brandRow()

                // Our own server, not a destination: the header and footer keep it
                // apart from "Connect a Discord channel" above.
                Section {
                    Link(destination: discordURL) {
                        Label("Join us on Discord", systemImage: "bubble.left.and.bubble.right")
                    }
                } header: {
                    Text("Community")
                } footer: {
                    Text("Get help and share ideas")
                }
                .brandRow()

                Section {
                    Toggle("Ask me to rate Postitheka", isOn: $prompter.isEnabled)
                        .tint(.accentColor)
                }
                .brandRow()

                Section {
                    Button("Sign out", role: .destructive) { model.signOut() }
                        .disabled(deleting)
                }
                .brandRow()

                // AUTH-003. "Account" is a destination on this screen, so the header says which
                // one this is.
                Section {
                    Button(role: .destructive) {
                        confirmingDeletion = true
                    } label: {
                        if deleting { ProgressView() } else { Text("Delete account") }
                    }
                    .disabled(deleting)
                } header: {
                    Text("Your Postitheka account")
                } footer: {
                    if let deletionError {
                        Text(deletionError).foregroundStyle(.red)
                    } else {
                        Text("Deletes your account and everything in it.")
                    }
                }
                .brandRow()
            }
            .brandBackdrop()
            .navigationTitle("Accounts")
            .sheet(isPresented: $connecting) { ConnectDiscordView() }
            .sheet(isPresented: Binding(get: { editingDefaults != nil }, set: { if !$0 { editingDefaults = nil } })) {
                if let brand = editingDefaults {
                    DefaultCommentSheet(brand: brand) { await model.setDefaultFirstComment(brand, to: $0) }
                }
            }
            .alert("Brand", isPresented: Binding(get: { labelling != nil }, set: { if !$0 { labelling = nil } }), presenting: labelling) { account in
                TextField("Brand", text: $brandDraft)
                Button("Save") {
                    Task { brandError = await model.setBrand(account, to: brandDraft) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { account in
                Text("The product \(account.display_name) posts for. Leave it empty for none.")
            }
            .alert("Delete your Postitheka account?", isPresented: $confirmingDeletion) {
                Button("Delete everything", role: .destructive) { Task { await deleteAccount() } }
                Button("Keep my account", role: .cancel) {}
            } message: {
                Text("This deletes your connected accounts, every post and file, and any assistant keys. Scheduled posts will not go out. Posts already published stay on their platforms. It cannot be undone.")
            }
        }
    }

    private func deleteAccount() async {
        deleting = true
        deletionError = nil
        deletionError = await model.deleteAccount()
        deleting = false
    }

    private func connect(_ platform: Platform) async {
        opening = platform
        outcome = nil
        outcome = await model.connect(platform, in: webAuthentication)
        opening = nil
    }
}

/// Edits what a brand's posts carry as their first comment to begin with.
private struct DefaultCommentSheet: View {
    let brand: BrandRecord
    /// Returns what went wrong, or nil when it was saved.
    let save: (String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var comment: String
    @State private var saving = false
    @State private var error: String?

    init(brand: BrandRecord, save: @escaping (String) async -> String?) {
        self.brand = brand
        self.save = save
        _comment = State(initialValue: brand.default_first_comment ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Hashtags and links", text: $comment, axis: .vertical)
                        .lineLimit(2...6)
                } header: {
                    Text("First comment")
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text("Leave it empty for none.")
                    }
                }
                .brandRow()
            }
            .brandBackdrop()
            .navigationTitle(brand.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            saving = true
                            error = await save(comment)
                            saving = false
                            if error == nil { dismiss() }
                        }
                    }
                    .disabled(saving)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct NoAccounts: View {
    var body: some View {
        VStack(spacing: 8) {
            Image("Mascot")
                .resizable()
                .scaledToFit()
                .frame(height: 112)
                .accessibilityHidden(true)
            Text("No accounts").font(.headline)
            Text("Connect a destination to publish to it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Invite from the #postitheka channel of our community server.
private let discordURL = URL(string: "https://discord.gg/nYhWNMRJC")!
