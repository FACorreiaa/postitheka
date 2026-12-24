import Foundation
import Testing
@testable import PostithekaKit

/// From picking a file to having it uploaded (IOS-004).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AttachTests {
    let big = VideoPlanTests.video(bytes: 200 << 20, type: "video/quicktime", plays: false)

    func composer(_ stub: StubTransport, _ uploader: StubUploader, _ converter: StubConverter) -> Composer {
        let c = Composer(api: API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub), uploader: uploader, converter: converter)
        c.accounts = [Account(id: "a1", platform: .discord, display_name: "#general", created_at: .now)]
        // A platform with room beside Discord's 20 MB, so nothing has to be small until it is chosen.
        c.rules = [.discord: discordRules, .linkedin: VideoPlanTests.rules()]
        return c
    }

    static func upload(_ id: String) -> String {
        #"{"media_id":"\#(id)","upload_url":"http://storage/\#(id)","method":"PUT","headers":{},"expires_at":"2026-12-23T10:00:00Z"}"#
    }

    func file(_ name: String = UUID().uuidString + ".mov") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data("video".utf8).write(to: url)
        return url
    }

    @Test func aVideoIsConvertedBeforeItsUploadIsReserved() async throws {
        let stub = StubTransport([(201, Self.upload("m1"))]), uploader = StubUploader(), converter = StubConverter(big)
        let c = composer(stub, uploader, converter)
        await c.attach(file: try file(), contentType: "video/quicktime", size: big.size)

        let a = try #require(c.attachments.first)
        #expect(a.mediaID == "m1" && a.error == nil)
        #expect(a.contentType == "video/mp4" && a.size == StubConverter.madeSize)
        #expect(stub.sent[0].body.contains(#""size_bytes" : \#(StubConverter.madeSize)"#), "\(stub.sent[0].body)")
        #expect(stub.sent[0].body.contains("mp4"))
        #expect(uploader.files == [a.file], "the converted file is the one sent")
        #expect(converter.plans.first?.target?.maxBytes == 1 << 30, "no stamp chosen, so only what the roomiest takes")
    }

    @Test func aStampChosenLaterCanHaveTheVideoMadeToFit() async throws {
        let stub = StubTransport([(201, Self.upload("m1")), (201, Self.upload("m2"))]), uploader = StubUploader(), converter = StubConverter(big)
        converter.madeSizes = [100 << 20, 10 << 20]
        let c = composer(stub, uploader, converter)
        let original = try file()
        await c.attach(file: original, contentType: "video/quicktime", size: big.size)
        let id = try #require(c.attachments.first?.id)
        #expect(!c.canFit(id), "no stamp objects yet")
        let first = c.attachments[0].file

        c.selected = ["a1"]
        #expect(!c.problems(for: c.accounts[0]).isEmpty)
        #expect(c.canFit(id))
        await c.fit(id)

        #expect(c.problems(for: c.accounts[0]).isEmpty)
        #expect(!c.canFit(id))
        #expect(c.attachments[0].mediaID == "m2")
        #expect(converter.sources == [original, original], "converted from the original, not from a copy already converted")
        #expect(!FileManager.default.fileExists(atPath: first.path), "the first copy is gone")
    }

    @Test func aVideoThatCannotFitIsNotOffered() async throws {
        let long = VideoPlanTests.video(seconds: 3600, bytes: 900 << 20)
        let c = composer(StubTransport([(201, Self.upload("m1"))]), StubUploader(), StubConverter(long))
        c.selected = ["a1"]
        await c.attach(file: try file(), contentType: "video/mp4", size: long.size)
        #expect(!c.problems(for: c.accounts[0]).isEmpty)
        #expect(!c.canFit(c.attachments[0].id))
    }

    /// The plan falls back to what the roomiest platform takes, which is no help to this stamp.
    @Test func aSmallerCopyThatWouldStillBeTooHeavyIsNotOffered() async throws {
        let long = VideoPlanTests.video(seconds: 3600, bytes: 2 << 30)
        let converter = StubConverter(long)
        converter.madeSizes = [900 << 20]
        let c = composer(StubTransport([(201, Self.upload("m1"))]), StubUploader(), converter)
        await c.attach(file: try file(), contentType: "video/mp4", size: long.size)
        #expect(c.attachments[0].mediaID == "m1")
        c.selected = ["a1"]
        #expect(!c.canFit(c.attachments[0].id))
    }

    @Test func aVideoThatCannotBeConvertedIsSentAsItIs() async throws {
        let converter = StubConverter(big)
        converter.fails = true
        let uploader = StubUploader()
        let c = composer(StubTransport([(201, Self.upload("m1"))]), uploader, converter)
        let original = try file()
        await c.attach(file: original, contentType: "video/quicktime", size: big.size)
        #expect(uploader.files == [original])
        #expect(c.attachments.first?.mediaID == "m1" && c.attachments.first?.contentType == "video/quicktime")
    }

    /// A background upload can start after its address expired: storage answers 403.
    @Test func anExpiredAddressIsReservedAgainOnce() async throws {
        let stub = StubTransport([(201, Self.upload("m1")), (201, Self.upload("m2"))]), uploader = StubUploader()
        uploader.refusals = [403]
        let c = composer(stub, uploader, StubConverter(nil))
        await c.attach(file: try file("\(UUID()).jpg"), contentType: "image/jpeg", size: 5)
        #expect(c.attachments.first?.mediaID == "m2")

        let again = StubUploader()
        again.refusals = [403, 403]
        let d = composer(StubTransport([(201, Self.upload("m1")), (201, Self.upload("m2")), (201, Self.upload("m3"))]), again, StubConverter(nil))
        await d.attach(file: try file("\(UUID()).jpg"), contentType: "image/jpeg", size: 5)
        #expect(d.attachments.first?.mediaID == nil && d.attachments.first?.error != nil)
        #expect(again.files.count == 2)
    }

    /// The app suspended while asking for an address loses the connection. Asking again is safe.
    @Test func aDroppedReservationIsAskedForAgain() async throws {
        let stub = StubTransport([(201, Self.upload("m1"))])
        stub.failNext = true
        let c = composer(stub, StubUploader(), StubConverter(nil))
        await c.attach(file: try file("\(UUID()).jpg"), contentType: "image/jpeg", size: 5)
        #expect(c.attachments.first?.mediaID == "m1")
    }

    @Test func removingAFileStopsItsUploadAndDeletesIt() async throws {
        let uploader = StubUploader()
        uploader.hangs = true
        let c = composer(StubTransport([(201, Self.upload("m1"))]), uploader, StubConverter(nil))
        let url = try file("\(UUID()).jpg")
        let work = Task { await c.attach(file: url, contentType: "image/jpeg", size: 5) }
        while uploader.files.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        c.remove(c.attachments[0].id)
        await work.value
        #expect(uploader.cancelled)
        #expect(c.attachments.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func publishingDeletesTheFilesUnlessTheyAreHandedOver() async throws {
        for handedOver in [false, true] {
            let stub = StubTransport([(201, Self.upload("m1"))])
            let c = composer(stub, StubUploader(), StubConverter(nil))
            c.selected = ["a1"]
            let url = try file("\(UUID()).jpg")
            await c.attach(file: url, contentType: "image/jpeg", size: 5)
            if handedOver { c.handTo = [.whatsapp] }
            stub.enqueue(201, handedOver
                ? postJSON.replacingOccurrences(of: #""targets":["#, with: #""targets":[{"id":"t2","platform":"whatsapp","status":"handing_off"},"#)
                : postJSON)
            #expect(await c.publish() != nil)
            #expect(FileManager.default.fileExists(atPath: url.path) == handedOver)
        }
    }
}

final class StubUploader: Uploader, @unchecked Sendable {
    private let lock = NSLock()
    private var _files: [URL] = []
    private var _cancelled = false
    var refusals: [Int] = []
    var hangs = false
    var files: [URL] { lock.withLock { _files } }
    var cancelled: Bool { lock.withLock { _cancelled } }

    func upload(file: URL, to _: Upload, progress _: @escaping @Sendable (Double) -> Void) async throws {
        let refusal: Int? = lock.withLock {
            _files.append(file)
            return refusals.isEmpty ? nil : refusals.removeFirst()
        }
        if let refusal { throw UploadRefused(status: refusal) }
        if hangs {
            do { try await Task.sleep(for: .seconds(30)) } catch {
                lock.withLock { _cancelled = true }
                throw error
            }
        }
    }
}

final class StubConverter: VideoConverting, @unchecked Sendable {
    static let madeSize: Int64 = 1 << 20
    private let lock = NSLock()
    private let source: VideoSource?
    private var _plans: [VideoPlan] = []
    private var _sources: [URL] = []
    var madeSizes: [Int64] = []
    var fails = false
    var plans: [VideoPlan] { lock.withLock { _plans } }
    var sources: [URL] { lock.withLock { _sources } }

    init(_ source: VideoSource?) { self.source = source }

    func inspect(_: URL) async -> VideoSource? { source }

    func convert(_ file: URL, by plan: VideoPlan, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> VideoSource {
        if fails { throw URLError(.cannotDecodeContentData) }
        try Data("made".utf8).write(to: output)
        progress(0.5)
        return lock.withLock {
            _plans.append(plan)
            _sources.append(file)
            return VideoSource(contentType: "video/mp4", size: madeSizes.isEmpty ? Self.madeSize : madeSizes.removeFirst(), facts: source!.facts, frameRate: 30, playsEverywhere: true)
        }
    }
}
