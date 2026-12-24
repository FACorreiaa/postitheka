import AVFoundation
import Testing
@testable import PostithekaKit

/// Runs the real converter on a video made here: noise, the hardest thing to compress.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class VideoConverterTests { // a class for its deinit: the recordings are large
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("converter-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A HEVC recording as an iPhone stores a portrait one: sideways, with a rotation.
    func recording(width: Int = 1280, height: Int = 720, seconds: Int = 4, codec: AVVideoCodecType = .hevc, rotated: Bool = true) async throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ])
        if rotated { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000,
        ])
        writer.add(input)
        writer.add(sound)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+38.7223-009.1393/" as NSString
        writer.metadata = [place]
        guard writer.startWriting() else { throw try #require(writer.error) }
        writer.startSession(atSourceTime: .zero)
        // At the same time as the pictures: the writer holds back one track until the other catches up.
        nonisolated(unsafe) let track = sound
        let silence = Task {
            for second in 0..<seconds {
                while !track.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                track.append(try Self.silence(second: second))
            }
            track.markAsFinished()
        }
        var seed: UInt64 = 7
        for n in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(frames.pixelBufferPool), &buffer)
            let picture = try #require(buffer)
            CVPixelBufferLockBaseAddress(picture, [])
            let words = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt64.self)
            for i in 0..<(CVPixelBufferGetBytesPerRow(picture) * height / 8) {
                if i % 8 == 0 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407 }
                words[i] = seed
            }
            CVPixelBufferUnlockBaseAddress(picture, [])
            frames.append(picture, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
        input.markAsFinished()
        try await silence.value
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    static func silence(second: Int) throws -> CMSampleBuffer {
        var stream = AudioStreamBasicDescription(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 88200, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 88200, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let bytes = try #require(block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: bytes, offsetIntoDestination: 0, dataLength: 88200)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bytes, formatDescription: try #require(format), sampleCount: 44100, presentationTimeStamp: CMTime(value: CMTimeValue(second), timescale: 1), packetDescriptions: nil, sampleBufferOut: &sample)
        return try #require(sample)
    }

    func codecs(_ url: URL) async throws -> Set<FourCharCode> {
        var out = Set<FourCharCode>()
        for track in try await AVURLAsset(url: url).load(.tracks) {
            for format in try await track.load(.formatDescriptions) { out.insert(CMFormatDescriptionGetMediaSubType(format)) }
        }
        return out
    }

    @Test func readsWhatAnIPhoneRecordingIs() async throws {
        let source = try #require(await VideoConverter().inspect(try await recording()))
        #expect(source.facts.width == 720 && source.facts.height == 1280)
        #expect(source.contentType == "video/quicktime")
        #expect(!source.playsEverywhere)
        #expect(abs(source.frameRate - 30) < 1)
    }

    @Test func encodesToAFileThatFitsAndKeepsItsLengthShapeAndSound() async throws {
        let file = try await recording()
        let converter = VideoConverter()
        let source = try #require(await converter.inspect(file))
        let limit: Int64 = 1_500_000
        #expect(source.size > limit)
        let rules = VideoPlanTests.rules(bytes: limit)
        let plan = VideoPlan(for: source, offered: [rules], chosen: [rules])
        #expect(plan.target != nil)

        let seen = Progress()
        let out = folder.appendingPathComponent("out.mp4")
        let made = try await converter.convert(file, by: plan, to: out) { seen.add($0) }

        #expect(made.size <= limit, "\(made.size) bytes")
        #expect(made.contentType == "video/mp4")
        #expect(made.playsEverywhere)
        #expect(abs(try #require(made.facts.durationMs) - 4000) < 100)
        #expect(try #require(made.facts.height) > (try #require(made.facts.width)), "still upright")
        #expect(try await codecs(out) == [kCMVideoCodecType_H264, kAudioFormatMPEG4AAC])
        #expect(seen.values.count > 3 && seen.values == seen.values.sorted() && seen.values.last! <= 1)
        #expect(VideoPlan(for: made, offered: [rules], chosen: [rules]) == .keep, "a converted file is not converted again")
    }

    @Test(arguments: [false, true]) func theFileDoesNotSayWhereItWasRecorded(encoded: Bool) async throws {
        let file = try await recording(seconds: 1, codec: encoded ? .hevc : .h264)
        #expect(try await !AVMetadataItem.metadataItems(from: AVURLAsset(url: file).load(.metadata), filteredByIdentifier: .quickTimeMetadataLocationISO6709).isEmpty)
        let source = try #require(await VideoConverter().inspect(file))
        let plan = VideoPlan(for: source, offered: [VideoPlanTests.rules()], chosen: [])
        #expect((plan == .rewrap) == !encoded)
        let out = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        let made = try await VideoConverter().convert(file, by: plan, to: out) { _ in }
        #expect(made.contentType == "video/mp4" && made.playsEverywhere)
        #expect(made.facts.width == 720 && made.facts.height == 1280)
        for format in try await AVURLAsset(url: out).load(.availableMetadataFormats) {
            let items = try await AVURLAsset(url: out).loadMetadata(for: format)
            #expect(!items.contains { ($0.identifier?.rawValue ?? "").lowercased().contains("location") || ($0.identifier?.rawValue ?? "").contains("%A9xyz") })
        }
    }

    /// At many moments, because one is not enough: cancelling the reader from outside left a read
    /// waiting for good after a handful of tries.
    @Test func cancellingStopsAtAnyMomentAndLeavesNoFile() async throws {
        let file = try await recording(width: 1920, height: 1080, seconds: 6)
        let source = try #require(await VideoConverter().inspect(file))
        let plan = VideoPlan(for: source, offered: [VideoPlanTests.rules()], chosen: [])
        for n in 0..<20 {
            let out = folder.appendingPathComponent("cancelled-\(n).mp4")
            let work = Task { try await VideoConverter().convert(file, by: plan, to: out) { _ in } }
            try await Task.sleep(for: .milliseconds(n * 13))
            work.cancel()
            await #expect(throws: CancellationError.self) { _ = try await work.value }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }

    @Test func aFileThatIsNotAVideoIsNotRead() async throws {
        let url = folder.appendingPathComponent("not.mov")
        try Data("hello".utf8).write(to: url)
        #expect(await VideoConverter().inspect(url) == nil)
    }
}

final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    var values: [Double] { lock.withLock { all } }
    func add(_ v: Double) { lock.withLock { all.append(v) } }
}
