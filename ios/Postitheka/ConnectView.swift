import PostithekaKit
import SwiftUI

/// Connect an AI assistant (MCP-001): keys for the MCP endpoint, and the
/// message that has an assistant build its own connector. Reached from
/// Accounts. The headline stays generic; a named assistant is only a step
/// label (App Store guidance, owner 2026-12-17).
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var keys: [AgentKey] = []
    @State private var name = "Muse"
    @State private var prepare = true
    // Never on by default: a key that publishes without anyone pressing
    // Publish is chosen, not inherited.
    @State private var publish = false
    @State private var issued: CreatedAgentKey?
    @State private var error: String?
    @State private var busy = false
    @State private var copied = false

    private var scope: AgentKeyScope { publish ? .publish : prepare ? .draft : .read }

    private var message: String? {
        model.baseURL.map { MCPSetup.message(url: MCPSetup.url(base: $0)) }
    }

    var body: some View {
        List {
            Section {
                Text("Let an AI assistant read your posts and accounts, and prepare posts for you to publish. You choose what each key may do, and can revoke it at any time.")
                    .foregroundStyle(.secondary)
            }
            .brandRow()

            // Each example is one the default key (check and prepare) can answer, with the
            // internal/mcp tool that answers it. Publishing is left out: it needs a key
            // made to publish, which is off unless chosen.
            Section {
                // list_posts, get_post
                Text("“Did yesterday’s post go out everywhere?”")
                // check_post, against the accounts list_accounts returns; stores nothing
                Text("“Will this post fit every account I picked?”")
                // create_draft: stores nothing, returns a link to the composer
                VStack(alignment: .leading, spacing: 4) {
                    Text("“Draft a post about Friday’s launch.”")
                    Text("It drafts a post you finish in Postitheka.")
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
                if let base = model.baseURL {
                    Link(destination: MCPSetup.guideURL(base: base)) {
                        Label("Learn more", systemImage: "safari")
                    }
                }
            } header: {
                Text("What can it do?")
            }
            .brandRow()

            if let message {
                Section {
                    Label("Create a key below and copy it.", systemImage: "1.circle")
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Send this message to your assistant, such as Muse.", systemImage: "2.circle")
                        Text(message)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(10)
                            .background(Brand.night, in: .rect(cornerRadius: 8))
                    }
                    Label("Enter the key only in the secure prompt your assistant opens, never in the chat.", systemImage: "3.circle")
                    Button(copied ? "Copied" : "Copy message", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = message
                        copied = true
                    }
                    // The message only: never the key.
                    ShareLink(item: message) {
                        Label("Send setup to my computer", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("Steps")
                } footer: {
                    Text(MCPSetup.safetyLine)
                }
                .brandRow()
            }

            if let issued {
                Section {
                    Text(issued.key)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button("Copy key", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = issued.key
                    }
                } header: {
                    Text("Your key for \(issued.agent_key.name), shown once")
                } footer: {
                    Text("Postitheka will not show it again. If you lose it, revoke it and create another.")
                }
                .brandRow()
            }

            Section {
                TextField("Name", text: $name)
                Toggle("Check and prepare posts", isOn: Binding(get: { prepare || publish }, set: { prepare = $0 }))
                    .disabled(publish)
                    .tint(.accentColor)
                Toggle("Publish posts without me", isOn: $publish)
                    .tint(.red)
                if publish {
                    Text("With this key, an assistant can post to every connected account without you pressing Publish. Leave this off unless you mean it.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button(busy ? "Creating…" : "Create key") {
                    Task { await create() }
                }
                .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("New key")
            } footer: {
                Text("This key: \(scope.label).")
            }
            .brandRow()

            if let error {
                Section { Text(error).foregroundStyle(.red) }.brandRow()
            }

            if !keys.isEmpty {
                Section("Keys") {
                    ForEach(keys, id: \.id) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(key.name)
                            Text("\(key.scope.label) · \(key.display_prefix)…").font(.caption).foregroundStyle(.secondary)
                            Text(status(of: key)).font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            if key.revoked_at == nil {
                                Button("Revoke", role: .destructive) {
                                    Task { await revoke(key) }
                                }
                            }
                        }
                    }
                }
                .brandRow()
            }
        }
        .brandBackdrop()
        .navigationTitle("Connect your AI assistant")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func status(of key: AgentKey) -> String {
        if let revoked = key.revoked_at { return "Revoked \(revoked.formatted(date: .abbreviated, time: .omitted))" }
        if let used = key.last_used_at { return "Last used \(used.formatted(date: .abbreviated, time: .omitted))" }
        return "Not used yet"
    }

    private func load() async {
        do { keys = try await model.api.agentKeys() } catch { self.error = error.localizedDescription }
    }

    private func create() async {
        busy = true
        defer { busy = false }
        do {
            issued = try await model.api.createAgentKey(name: name.trimmingCharacters(in: .whitespaces), scope: scope)
            publish = false
            error = nil
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func revoke(_ key: AgentKey) async {
        do {
            try await model.api.revokeAgentKey(id: key.id)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
