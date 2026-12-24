import Foundation

/// A video file as it is, before or after converting it.
public struct VideoSource: Sendable, Equatable {
    public var contentType: String
    public var size: Int64
    public var facts: VideoFacts
    public var frameRate: Double
    /// H.264 with AAC or no sound: what every platform that takes a video plays.
    public var playsEverywhere: Bool

    public init(contentType: String, size: Int64, facts: VideoFacts, frameRate: Double, playsEverywhere: Bool) {
        self.contentType = contentType
        self.size = size
        self.facts = facts
        self.frameRate = frameRate
        self.playsEverywhere = playsEverywhere
    }
}

/// What to encode a video to.
public struct VideoTarget: Sendable, Equatable {
    public static let audioBitsPerSecond = 128_000

    public var width: Int
    public var height: Int
    public var frameRate: Double
    public var videoBitsPerSecond: Int
    /// The converter tries again, lower, when the file comes out over this.
    public var maxBytes: Int64?

    /// The same video in `share` of the bits, with as much less picture to spend them on.
    func lowered(by share: Double) -> VideoTarget {
        var out = self
        out.videoBitsPerSecond = Int(Double(videoBitsPerSecond) * share)
        out.width = VideoPlan.even(Double(width) * share.squareRoot())
        out.height = VideoPlan.even(Double(height) * share.squareRoot())
        return out
    }
}

/// What is done to a video on the device before it is uploaded (IOS-004), so the server never
/// needs ffmpeg. Decided from the platforms' rules alone; no platform is named here.
///
/// Codec and size in pixels follow every platform the server offers, chosen or not: that costs
/// little, and a stamp chosen later then takes the same file. The file size follows only the
/// stamps chosen now, because fitting the smallest limit would spoil the video for the rest, and
/// never goes over what the most generous platform takes: the server reserves nothing bigger.
public enum VideoPlan: Sendable, Equatable {
    /// Upload the file as it is.
    case keep
    /// The right codecs in the wrong container: copied into an MP4, losing nothing.
    case rewrap
    case encode(VideoTarget)

    public var target: VideoTarget? {
        if case .encode(let target) = self { target } else { nil }
    }

    /// Below this a video is not worth posting; its stamp says it is too big instead.
    static let leastBitsPerSecond = 250_000.0
    /// Bits for each pixel of each frame. H.264 looks clean at the first and
    /// starts to break into blocks under the second.
    static let goodBitsPerPixel = 0.1
    static let leastBitsPerPixel = 0.06

    /// `otherBytes` is what the post's other files weigh, for platforms with a limit on the total.
    public init(for video: VideoSource, offered: [Rules], chosen: [Rules], otherBytes: Int64 = 0) {
        guard let w = video.facts.width, let h = video.facts.height, let ms = video.facts.durationMs, w > 0, h > 0, ms > 0 else {
            self = .keep
            return
        }
        let seconds = Double(ms) / 1000
        let rate = video.frameRate > 0 ? min(video.frameRate, 60) : 30

        // The rules limit the width only. The long side is held to it, so an upright video is
        // not left with more lines than phones decode.
        let widest = offered.map(\.max_video_width).filter { $0 > 0 }.min() ?? .max
        let scale = min(1, Double(widest) / Double(max(w, h)))

        // The chosen stamps' limit, or if the video is too long for that one, the roomiest platform's.
        let ceiling = Self.ceiling(offered)
        let limits = [[Self.budget(chosen, otherBytes: otherBytes), ceiling].compactMap(\.self).min(), ceiling].compactMap(\.self)
        // 7% for the container and an encoder that runs over.
        func affordable(_ bytes: Int64) -> Double { Double(bytes) * 8 * 0.93 / seconds - Double(VideoTarget.audioBitsPerSecond) }
        let budget = limits.first { affordable($0) >= Self.leastBitsPerSecond }

        if video.playsEverywhere && scale == 1 && video.size <= budget ?? .max {
            self = video.contentType == "video/mp4" ? .keep : .rewrap
            return
        }

        var pixels = Double(w) * Double(h) * scale * scale
        var frames = rate
        var bits = pixels * frames * Self.goodBitsPerPixel
        if let budget, bits > affordable(budget) {
            bits = affordable(budget)
            if pixels * frames * Self.leastBitsPerPixel > bits { frames = min(frames, 30) }
            pixels = min(pixels, bits / (frames * Self.leastBitsPerPixel))
        }
        let shrink = (pixels / (Double(w) * Double(h))).squareRoot()
        self = .encode(VideoTarget(
            width: Self.even(Double(w) * shrink), height: Self.even(Double(h) * shrink), frameRate: frames,
            videoBitsPerSecond: Int(bits), maxBytes: budget
        ))
    }

    /// The most a video may weigh for every one of `rules`; nil when nothing is chosen.
    static func budget(_ rules: [Rules], otherBytes: Int64) -> Int64? {
        rules.filter { $0.max_media > 0 }.flatMap { r in
            [perFile(r)] + (r.max_total_media_bytes > 0 ? [r.max_total_media_bytes - otherBytes] : [])
        }.min()
    }

    /// The biggest video any platform offered takes, as `Registry.AcceptsUpload` in Go works it out.
    private static func ceiling(_ rules: [Rules]) -> Int64? {
        rules.filter { $0.media_types.contains("video/mp4") }.map(perFile).max()
    }

    private static func perFile(_ r: Rules) -> Int64 { r.max_video_bytes > 0 ? r.max_video_bytes : r.max_media_bytes }

    /// H.264 stores colour for every two pixels, so a side cannot be odd.
    static func even(_ side: Double) -> Int { max(2, Int((side / 2).rounded()) * 2) }
}
