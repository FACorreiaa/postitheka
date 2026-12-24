import PhotosUI
import PostithekaKit
import SwiftUI

/// Write once, choose the stamps, publish. Each stamp is a connected account;
/// it shows what its platform would object to while the post is written.
struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @State private var picked: [PhotosPickerItem] = []
    @State private var scheduling = false
    @FocusState private var editing: Bool

    var body: some View {
        @Bindable var composer = model.composer
        NavigationStack {
            Form {
                Section {
                    TextField("What's happening?", text: $composer.text, axis: .vertical)
                        .lineLimit(5...12)
                        .focused($editing)
                    if !composer.attachments.isEmpty {
                        AttachmentStrip(composer: composer)
                    }
                    ForEach(composer.attachments.filter(\.isUploading)) { item in
                        ProgressView(value: item.progress) {
                            Text(item.isConverting ? "Converting the video" : "Uploading")
                                .font(.caption).foregroundStyle(Color.secondary)
                        }
                        .accessibilityHidden(true) // said by the file's own spinner above
                    }
                    ForEach(composer.attachments.filter { composer.canFit($0.id) }) { item in
                        FitRow(item: item, composer: composer)
                    }
                    ForEach(composer.attachments.filter { $0.error != nil }) { item in
                        Text(item.error ?? "").font(.callout).foregroundStyle(.red)
                    }
                    // `.current`: left to itself the picker re-encodes an HEVC video before handing
                    // it over, with nothing on screen, and the composer would then do it again.
                    PhotosPicker(selection: $picked, maxSelectionCount: 10, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        Label("Add photos or videos", systemImage: "photo.on.rectangle")
                    }
                } footer: {
                    Text("\(countText(composer.text)) characters")
                        .contentTransition(.numericText())
                }
                .brandRow()

                // POST-002: hashtags and links go under the post, not in it.
                Section {
                    TextField("Hashtags and links", text: $composer.firstComment, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($editing)
                } header: {
                    Text("First comment")
                } footer: {
                    Text("Posted under the post once it is out.")
                }
                .brandRow()

                Section("Stamps") {
                    if model.accounts.isEmpty {
                        // The assisted stamps below need no account, so the line names them.
                        Text("Nothing connected yet. \(ShareSheet.platforms.map(\.displayName).formatted(.list(type: .and))), below, need no account.")
                            .foregroundStyle(.secondary)
                        // Back to the first run (ONB-001), which lists every destination.
                        Button("Choose a destination") { model.firstRun.reopen() }
                    }
                    let brands = PostithekaKit.brands(of: composer.accounts)
                    if !brands.isEmpty {
                        Picker("Brand", selection: Binding(
                            get: { composer.brand },
                            set: { composer.brandChoice = $0 }
                        )) {
                            Text("All").tag(BrandFilter.all)
                            ForEach(brands, id: \.self) { Text($0).tag(BrandFilter.brand($0)) }
                        }
                        .tint(.accentColor)
                    }
                    ForEach(composer.shown, id: \.id) { account in
                        StampRow(account: account, composer: composer)
                        if composer.chosen.contains(where: { $0.id == account.id }) {
                            ForEach(composer.fields(for: account), id: \.key) { field in
                                OptionRow(field: field, accountID: account.id, composer: composer)
                            }
                        }
                    }
                    ForEach(ShareSheet.platforms, id: \.self) { platform in
                        AssistedStamp(platform: platform, composer: composer)
                    }
                }
                .brandRow()

                Section {
                    Toggle("Schedule", isOn: $scheduling.animation())
                        .tint(.accentColor)
                    if scheduling {
                        DatePicker("Send at", selection: Binding(
                            get: { composer.scheduledAt ?? .now.addingTimeInterval(3600) },
                            set: { composer.scheduledAt = $0 }
                        ), in: Date.now...)
                    }
                }
                .brandRow()

                if let reason = composer.waitingFor {
                    Section { Text(reason).font(.callout).foregroundStyle(.secondary) }.brandRow()
                }
                if let error = composer.error {
                    Section { Text(error).foregroundStyle(.red) }.brandRow()
                }
                ForEach(composer.issues(for: nil), id: \.self) { issue in
                    Text(issue.message).foregroundStyle(.red).brandRow()
                }
            }
            .brandBackdrop()
            .navigationTitle("Compose")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(scheduling ? "Schedule" : "Publish") {
                        editing = false
                        Task {
                            if let post = await composer.publish() {
                                model.published(post)
                                scheduling = false
                            }
                        }
                    }
                    .disabled(!composer.canPublish)
                }
            }
            .onChange(of: scheduling) { _, on in composer.scheduledAt = on ? .now.addingTimeInterval(3600) : nil }
            .onChange(of: composer.pendingHandoff?.id) { _, id in
                guard id != nil, let handoff = composer.pendingHandoff else { return }
                ShareSheet.present(handoff) { sent in
                    Task {
                        if let post = await composer.finishHandoff(sent: sent) {
                            model.replace(post)
                            if sent { model.reviewPrompter.recordSuccess() }
                        }
                    }
                }
            }
            .reviewPrompt(model.reviewPrompter, pausedWhile: composer.pendingHandoff != nil)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task {
                    await finishingInBackground {
                        for item in items {
                            if let media = try? await MediaImport.load(item) {
                                await composer.attach(file: media.file, contentType: media.contentType, size: media.size, video: media.video)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// One thing a post can set for a single destination, under its stamp.
private struct OptionRow: View {
    let field: PostOption
    let accountID: String
    @Bindable var composer: Composer

    var body: some View {
        TextField(field.required ? field.label : "\(field.label) (optional)", text: Binding(
            get: { composer.options[accountID]?[field.key] ?? "" },
            set: { composer.options[accountID, default: [:]][field.key] = $0 }
        ))
        .font(.callout)
        .padding(.leading, 36) // under the stamp's name, past its checkmark
    }
}

private struct StampRow: View {
    let account: Account
    let composer: Composer

    var body: some View {
        let stale = account.needsReconnect
        let chosen = composer.selected.contains(account.id) && !stale
        let problems = composer.problems(for: account) + composer.issues(for: account).map(\.message)
        Button {
            composer.toggle(account)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chosen ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.display_name).foregroundStyle(Brand.cream)
                    Text(account.platform.displayName).font(.caption).foregroundStyle(Color.secondary)
                    if stale {
                        Text("Needs reconnecting. Open Accounts to connect it again.").font(.caption).foregroundStyle(.red)
                    }
                    if chosen, let note = composer.note(for: account) {
                        Text(note).font(.caption).foregroundStyle(Color.secondary)
                    }
                    if chosen {
                        ForEach(problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
        }
        .disabled(stale)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// An assisted platform's stamp is not an account: choosing it opens the share
/// sheet after Publish, and the user sends the post from that platform's app.
/// WhatsApp has no posting API; Reddit is by hand by choice (RDT-002).
private struct AssistedStamp: View {
    let platform: Platform
    @Bindable var composer: Composer

    var body: some View {
        let name = platform.displayName
        let chosen = composer.handTo.contains(platform)
        Button {
            if chosen { composer.handTo.remove(platform) } else { composer.handTo.insert(platform) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chosen ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    // Explicit colours: inside a Form's Button, .primary and .secondary
                    // resolve against the tint and every line would turn gold.
                    Text(name).foregroundStyle(Brand.cream)
                    Text(ShareSheet.isInstalled(platform) ? hint : "\(name) is not installed on this phone")
                        .font(.caption).foregroundStyle(Color.secondary)
                    // A handoff carries the post only; there is no comment to hand over.
                    if chosen && !composer.firstComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Takes no first comment; the post goes alone.").font(.caption).foregroundStyle(Color.secondary)
                    }
                    if chosen && composer.scheduledAt != nil {
                        Text("Cannot be scheduled: it is handed over now").font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var hint: String {
        switch platform {
        case .reddit: "You choose the community and title in Reddit"
        default: "You send it from \(platform.displayName)"
        }
    }
}

private struct AttachmentStrip: View {
    let composer: Composer

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(composer.attachments) { item in
                    ZStack(alignment: .topTrailing) {
                        Thumbnail(file: item.file, isVideo: item.contentType.hasPrefix("video/"), covered: item.isUploading)
                            .frame(width: 72, height: 72)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay {
                                if item.isUploading {
                                    ProgressView(value: item.progress).progressViewStyle(.circular)
                                        .accessibilityLabel(item.isConverting ? "Converting" : "Uploading")
                                } else if item.error != nil {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                }
                            }
                        Button { composer.remove(item.id) } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .accessibilityLabel("Remove")
                    }
                }
            }
        }
    }
}

/// Offered when a stamp was chosen after the video went up and finds it too heavy (IOS-004).
private struct FitRow: View {
    let item: Attachment
    let composer: Composer

    var body: some View {
        Button {
            Task { await finishingInBackground { await composer.fit(item.id) } }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Make the video fit")
                Text("At \(formatBytes(item.size)) it is too big for a chosen stamp. This makes a smaller copy and uploads that.")
                    .font(.caption).foregroundStyle(Color.secondary)
            }
        }
    }
}

private struct Thumbnail: View {
    let file: URL
    let isVideo: Bool
    /// A spinner is drawn over it, which the camera symbol would show through.
    let covered: Bool

    var body: some View {
        if !isVideo, let image = UIImage(contentsOfFile: file.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Brand.sheet.overlay { if !covered { Image(systemName: "video").foregroundStyle(.secondary) } }
        }
    }
}
