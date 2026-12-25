import PostithekaInbox
import SwiftUI
import UIKit

/// "Postitheka" in the share sheet (IOS-005): copies the shared photos and videos into the app
/// group and says where they went. Nothing is decoded, converted or uploaded here: an extension
/// gets little memory and little time, and the app does all of that when it takes the files in.
final class ShareViewController: UIViewController {
    private let share = Share()
    private var copying: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        // The app is dark by its Info.plist, but this screen takes the sharing app's appearance.
        overrideUserInterfaceStyle = .dark
        let screen = UIHostingController(rootView: ShareView(share: share, cancel: { [weak self] in self?.cancel() }, done: { [weak self] in self?.done() }))
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)

        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] }
        copying = Task { await share.copy(items) }
    }

    private func cancel() {
        copying?.cancel()
        share.undo()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func done() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

/// One share: what was copied and what could not be.
@Observable
final class Share {
    private(set) var total = 0
    private(set) var copied: [URL] = []
    private(set) var failed = 0
    private(set) var finished = false
    private let inbox = SharedInbox()

    func copy(_ providers: [NSItemProvider]) async {
        total = providers.count
        for (index, provider) in providers.enumerated() {
            do {
                let file = try await copy(provider, index: index)
                // Cancelled while it was being fetched: `undo` could not know about this one.
                guard !Task.isCancelled else { return remove(file) }
                copied.append(file)
            } catch {
                failed += 1
            }
        }
        finished = true
    }

    func undo() {
        copied.forEach(remove)
        copied = []
    }

    private func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }

    private func copy(_ provider: NSItemProvider, index: Int) async throws -> URL {
        guard let inbox, let type = SharedInbox.type(toCopy: provider.registeredTypeIdentifiers) else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try await withCheckedThrowingContinuation { continuation in
            // The file is deleted as soon as the closure returns, so it is copied inside it.
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { file, error in
                continuation.resume(with: Result {
                    guard let file else { throw error ?? CocoaError(.fileReadUnknown) }
                    return try inbox.put(copyOf: file, index: index)
                })
            }
        }
    }
}

struct ShareView: View {
    let share: Share
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if share.finished {
                    Image(systemName: share.copied.isEmpty ? "exclamationmark.triangle" : "tray.and.arrow.down")
                        .font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(Brand.cream)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                } else {
                    // A video that is only in iCloud is downloaded first, which takes a while.
                    ProgressView()
                    Text("Adding to Postitheka").foregroundStyle(Brand.cream)
                }
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Brand.night)
            .toolbar {
                if share.finished {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                }
            }
        }
        // Named: an extension does not pick up the catalog's accent colour by itself.
        .tint(Color("AccentColor"))
    }

    private var title: String {
        if share.copied.isEmpty { return "Nothing was added" }
        return share.copied.count == 1 ? "Added to Postitheka" : "\(share.copied.count) files added to Postitheka"
    }

    private var detail: String {
        if share.copied.isEmpty { return "Postitheka could not read what was shared. Try adding it from the app." }
        let next = "Open Postitheka to write the post and choose where it goes."
        return share.failed == 0 ? next : "\(share.failed) could not be read. \(next)"
    }
}
