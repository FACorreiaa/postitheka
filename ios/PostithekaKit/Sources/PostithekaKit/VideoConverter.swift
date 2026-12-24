@preconcurrency import AVFoundation
import UniformTypeIdentifiers
import VideoToolbox

/// Reads and converts videos. A protocol so the composer is tested without encoding anything.
public protocol VideoConverting: Sendable {
    /// Nil when the file cannot be read as a video.
    func inspect(_ file: URL) async -> VideoSource?
    /// Writes `file` to `output` as `plan` says and returns what came out.
    func convert(_ file: URL, by plan: VideoPlan, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> VideoSource
}

/// The system stopped the work because the app left the screen: it gives the encoder to the app
/// in front. Worth starting again once this app is back.
public struct ConversionInterrupted: Error {}

public struct VideoConverter: VideoConverting {
    public init() {}

    public func inspect(_ file: URL) async -> VideoSource? {
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.load(.tracks), let video = tracks.first(where: { $0.mediaType == .video }),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        else { return nil }
        var playable = true
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let wanted = track.mediaType == .video ? kCMVideoCodecType_H264 : kAudioFormatMPEG4AAC
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            playable = playable && !formats.isEmpty && formats.allSatisfy { CMFormatDescriptionGetMediaSubType($0) == wanted }
        }
        return VideoSource(
            contentType: UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4",
            size: Int64(size),
            facts: await VideoFacts.read(from: file),
            frameRate: Double((try? await video.load(.nominalFrameRate)) ?? 0),
            playsEverywhere: playable
        )
    }

    public func convert(_ file: URL, by plan: VideoPlan, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> VideoSource {
        do {
            try? FileManager.default.removeItem(at: output)
            switch plan {
            case .keep: try FileManager.default.copyItem(at: file, to: output)
            case .rewrap: try await rewrap(file, to: output)
            case .encode(var target):
                try await Encoding(file: file, output: output, target: target, progress: progress).run()
                // An encoder aims at a bitrate and can miss, on a short or busy video most. Fewer
                // pixels as well as fewer bits: at one size there is a floor it cannot go under.
                var tries = 0
                while tries < 3, let limit = target.maxBytes, let size = fileSize(output), size > limit {
                    tries += 1
                    target = target.lowered(by: Double(limit) / Double(size) * 0.9)
                    try FileManager.default.removeItem(at: output)
                    try await Encoding(file: file, output: output, target: target, progress: { _ in }).run()
                }
            }
            try Task.checkCancellation()
            guard let made = await inspect(output) else { throw CocoaError(.fileReadCorruptFile) }
            return made
        } catch {
            try? FileManager.default.removeItem(at: output)
            if Task.isCancelled { throw CancellationError() }
            #if os(iOS)
            if (error as? AVError)?.code == .operationInterrupted { throw ConversionInterrupted() }
            #endif
            throw error
        }
    }

    private func rewrap(_ file: URL, to output: URL) async throws {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.featureUnsupported)
        }
        // A phone writes where a video was recorded into the file, and a post is public.
        export.metadataItemFilter = .forSharing()
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: output, as: .mp4)
    }

    private func fileSize(_ url: URL) -> Int64? {
        // A fresh URL: resource values are cached on the one that was asked before.
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}

/// One pass through a reader and a writer. `AVAssetExportSession` would be a few lines, but its
/// `fileLengthLimit` does not hold: asked for 6 MB it wrote 21 (macOS 27, 2026-12-23), and it
/// takes no bitrate.
///
/// Nothing from the original's metadata is copied, so the place it was recorded stays behind.
private struct Encoding {
    let file: URL
    let output: URL
    let target: VideoTarget
    let progress: @Sendable (Double) -> Void

    func run() async throws {
        let asset = AVURLAsset(url: file)
        let videos = try await asset.loadTracks(withMediaType: .video)
        guard let video = videos.first else { throw CocoaError(.fileReadCorruptFile) }
        let seconds = try await asset.load(.duration).seconds

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        // Drawn through a composition, which turns the picture upright and brings an iPhone's
        // HDR down to the ordinary colours H.264 carries.
        let composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        composition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((target.frameRate * 1000).rounded()))
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let pictures = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        pictures.videoComposition = composition
        pictures.alwaysCopiesSampleData = false

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: target.videoBitsPerSecond,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
        ]
        if target.maxBytes != nil {
            // Held to the average over any three seconds as well, or a busy scene overruns the file.
            compression[kVTCompressionPropertyKey_DataRateLimits as String] = [target.videoBitsPerSecond / 8 * 3, 3]
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: target.width, AVVideoHeightKey: target.height,
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: compression,
        ])
        var pumps = [Pump(from: pictures, to: videoInput) { [progress] time in
            if seconds > 0 { progress(min(1, time.seconds / seconds)) }
        }]

        // The first track is the plain one. A newer iPhone adds a second with spatial sound.
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let sound = AVAssetReaderAudioMixOutput(audioTracks: [audio], audioSettings: nil)
            pumps.append(Pump(from: sound, to: AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: VideoTarget.audioBitsPerSecond,
            ])) { _ in })
        }
        for pump in pumps {
            guard reader.canAdd(pump.output), writer.canAdd(pump.input) else { throw CocoaError(.featureUnsupported) }
            reader.add(pump.output)
            writer.add(pump.input)
        }

        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        writer.startSession(atSourceTime: .zero)
        let running = pumps
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for pump in running { group.addTask { await pump.run() } }
            }
        } onCancel: {
            // Not `reader.cancelReading()` from here: called while a pump is inside
            // `copyNextSampleBuffer`, it can leave that call waiting for good.
            running.forEach { $0.stop() }
        }

        guard !Task.isCancelled, reader.status == .completed, writer.status == .writing else {
            let error = reader.error ?? writer.error
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw error ?? CancellationError()
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}

/// Moves one track's samples from the reader to the writer whenever the writer wants more.
/// Only its own queue touches it once it runs, but for the flag `stop` raises.
private final class Pump: @unchecked Sendable {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "postitheka.video-converter")
    private let moved: (CMTime) -> Void
    private var finished = false
    private let lock = NSLock()
    private var stopped = false

    init(from output: AVAssetReaderOutput, to input: AVAssetWriterInput, moved: @escaping (CMTime) -> Void) {
        self.output = output
        self.input = input
        self.moved = moved
        input.expectsMediaDataInRealTime = false
    }

    /// Ends the track at its next sample. Safe from any thread.
    func stop() { lock.withLock { stopped = true } }

    func run() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while !finished && input.isReadyForMoreMediaData {
                    if !lock.withLock({ stopped }), let sample = output.copyNextSampleBuffer(), input.append(sample) {
                        moved(CMSampleBufferGetPresentationTimeStamp(sample))
                    } else {
                        finished = true
                        input.markAsFinished()
                        done.resume()
                    }
                }
            }
        }
    }
}
