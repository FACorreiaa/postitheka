import Foundation
import PostithekaInbox
import Testing

/// The folder the share extension and the app pass files through (IOS-005).
final class SharedInboxTests {
    let root: URL
    let folder: URL
    let inbox: SharedInbox

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        folder = root.appending(path: "Inbox")
        inbox = SharedInbox(folder: folder)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func file(_ name: String, _ content: String) throws -> URL {
        let url = root.appending(path: name)
        try Data(content.utf8).write(to: url)
        return url
    }

    /// Everything waiting, in the order the app gets it.
    private func takeAll() throws -> [String] {
        var all: [String] = []
        while let url = inbox.takeNext(to: { ext in root.appending(path: "\(UUID().uuidString).\(ext)") }) {
            all.append(try String(contentsOf: url, encoding: .utf8))
        }
        return all
    }

    @Test func aFileIsCopiedInAndTakenOnce() throws {
        let photo = try file("IMG_1.HEIC", "photo")
        #expect(inbox.isEmpty)
        _ = try inbox.put(copyOf: photo)
        #expect(!inbox.isEmpty)
        #expect(FileManager.default.fileExists(atPath: photo.path), "the shared file is not ours to move")

        let taken = try #require(inbox.takeNext { ext in root.appending(path: "taken.\(ext)") })
        #expect(taken.lastPathComponent == "taken.heic")
        #expect(try String(contentsOf: taken, encoding: .utf8) == "photo")
        #expect(inbox.isEmpty)
        #expect(try takeAll().isEmpty, "handed over twice")
    }

    @Test func filesComeOutInTheOrderTheyWereShared() throws {
        let now = Date.now
        // The same moment for one share's files: a clock tick is longer than a clone of a photo.
        for i in 0..<12 { _ = try inbox.put(copyOf: file("a\(i).jpg", "first \(i)"), index: i, now: now) }
        _ = try inbox.put(copyOf: file("b.jpg", "second"), index: 0, now: now.addingTimeInterval(1))
        #expect(try takeAll() == (0..<12).map { "first \($0)" } + ["second"])
    }

    /// The extension can be ended half way through a long video.
    @Test func aHalfCopiedFileIsNeverTaken() throws {
        let done = try inbox.put(copyOf: file("a.mov", "whole"))
        let half = folder.appending(path: "." + done.lastPathComponent)
        try Data("ha".utf8).write(to: half)
        #expect(try takeAll() == ["whole"])
        #expect(inbox.isEmpty)
        #expect(FileManager.default.fileExists(atPath: half.path), "it may still be being written")

        _ = inbox.takeNext(now: .now.addingTimeInterval(2 * 24 * 60 * 60)) { _ in root.appending(path: "x") }
        #expect(!FileManager.default.fileExists(atPath: half.path), "left behind for good")
    }

    @Test func aFileThatCannotBeTakenDoesNotStopTheOthers() throws {
        _ = try inbox.put(copyOf: file("a.jpg", "stuck"), index: 0)
        _ = try inbox.put(copyOf: file("b.png", "fine"), index: 1)
        let taken = inbox.takeNext { ext in
            ext == "jpg" ? root.appending(path: "no such folder/a.jpg") : root.appending(path: "b2.\(ext)")
        }
        #expect(taken?.lastPathComponent == "b2.png")
    }

    @Test func clearingEmptiesIt() throws {
        _ = try inbox.put(copyOf: file("a.jpg", "someone else's"))
        inbox.clear()
        #expect(inbox.isEmpty)
        #expect(try takeAll().isEmpty)
        _ = try inbox.put(copyOf: file("b.jpg", "next"))
        #expect(try takeAll() == ["next"])
    }

    @Test func aMissingFileIsAnError() {
        #expect(throws: (any Error).self) { try inbox.put(copyOf: root.appending(path: "gone.jpg")) }
        #expect(inbox.isEmpty)
    }

    @Test(arguments: [
        (["public.heic", "public.jpeg"], "public.heic"),
        (["com.apple.quicktime-movie"], "com.apple.quicktime-movie"),
        (["public.mpeg-4", "public.url"], "public.mpeg-4"),
        // A Live Photo is shared as its still: nothing posts the bundle.
        (["com.apple.live-photo-bundle", "com.apple.quicktime-movie", "public.jpeg"], "public.jpeg"),
        (["public.url", "public.plain-text"], nil),
        ([], nil),
    ] as [([String], String?)])
    func picksWhatToCopy(offered: [String], expected: String?) {
        #expect(SharedInbox.type(toCopy: offered) == expected)
    }
}
