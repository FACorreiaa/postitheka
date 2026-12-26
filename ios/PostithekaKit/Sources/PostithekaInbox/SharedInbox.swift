import Foundation
import UniformTypeIdentifiers

/// Where files shared from Photos and other apps wait for the app (IOS-005). iOS gives a share
/// extension no supported way to open its app (only Today and iMessage extensions may, by
/// `NSExtensionContext.open`'s documentation, checked 2026-12-24), so the extension leaves
/// copies here and the app attaches them the next time it is on screen.
///
/// No UserDefaults and no file dates: both would need a privacy manifest in the extension.
public struct SharedInbox: Sendable {
    public static let appGroup = "group.com.fernandocorreia.postitheka"

    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// The folder both share. Nil when the build is not signed for the app group.
    public init?(appGroup: String = Self.appGroup) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        self.init(folder: container.appendingPathComponent("Inbox", isDirectory: true))
    }

    /// Copies a file in. `index` keeps one share's files in order. It is copied under a hidden
    /// name and then renamed, so the app never takes half of one.
    @discardableResult
    public func put(copyOf file: URL, index: Int = 0, now: Date = .now) throws -> URL {
        try makeFolder()
        let name = String(format: "%015lld-%03d-", milliseconds(now), index) + UUID().uuidString + "." + file.pathExtension.lowercased()
        let partial = folder.appendingPathComponent("." + name), whole = folder.appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: file, to: partial)
            try FileManager.default.moveItem(at: partial, to: whole)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return whole
    }

    public var isEmpty: Bool { waiting().isEmpty }

    /// Moves the oldest file to where `destination` says, given its extension. Moved before it is
    /// used, so nothing is attached twice. Nil when there is nothing left that can be moved.
    public func takeNext(now: Date = .now, to destination: (String) -> URL) -> URL? {
        sweep(now)
        for file in waiting() {
            let taken = destination(file.pathExtension)
            if (try? FileManager.default.moveItem(at: file, to: taken)) != nil { return taken }
        }
        return nil
    }

    public func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Which of the types an app offers for one item to copy; nil when it is neither a photo nor
    /// a video. The first image wins, since the item's own format is listed first, and a Live
    /// Photo, which also offers its video, is shared as its still.
    public static func type(toCopy identifiers: [String]) -> String? {
        let first = { (kind: UTType) in identifiers.first { UTType($0)?.conforms(to: kind) == true } }
        return first(.image) ?? first(.movie)
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func waiting() -> [URL] {
        names().filter { !$0.hasPrefix(".") }.map(folder.appendingPathComponent)
    }

    /// Deletes what an extension that was ended left half copied, a day on.
    private func sweep(_ now: Date) {
        let old = milliseconds(now) - 24 * 60 * 60 * 1000
        for name in names() where name.hasPrefix(".") {
            guard let copied = Int64(name.dropFirst().prefix(15)), copied < old else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    private func makeFolder() throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true // copies of what the person already has
        try? kept.setResourceValues(values)
    }
}
