import Foundation
import Testing
@testable import PostithekaKit

/// What is done to a video before it is uploaded (IOS-004), from the platforms' rules alone.
struct VideoPlanTests {
    static func rules(width: Int = 0, bytes: Int64 = 1 << 30, total: Int64 = 0, types: [String] = ["image/jpeg", "video/mp4"]) -> Rules {
        Rules(max_text_length: 100, text_counting: .code_points, max_links: 0, max_media: 4, max_media_bytes: bytes, max_video_bytes: 0, max_total_media_bytes: total,
              media_types: types, requires_text: false, requires_media: false, video_alone: false,
              min_video_ms: 0, max_video_ms: 0, min_video_aspect: 0, max_video_aspect: 0, max_video_width: width, max_comment_length: 0, options: [])
    }

    static func video(_ w: Int = 1920, _ h: Int = 1080, seconds: Int = 60, bytes: Int64 = 60 << 20, type: String = "video/mp4", plays: Bool = true) -> VideoSource {
        VideoSource(contentType: type, size: bytes, facts: .init(durationMs: seconds * 1000, width: w, height: h), frameRate: 30, playsEverywhere: plays)
    }

    @Test func aVideoEveryPlatformTakesIsLeftAlone() {
        #expect(VideoPlan(for: Self.video(), offered: [Self.rules(width: 1920)], chosen: [Self.rules(width: 1920)]) == .keep)
    }

    @Test func aQuickTimeFileWithTheRightCodecsOnlyChangesItsWrapper() {
        #expect(VideoPlan(for: Self.video(type: "video/quicktime"), offered: [Self.rules()], chosen: []) == .rewrap)
    }

    @Test func anotherCodecIsEncodedAtItsOwnSize() throws {
        let plan = VideoPlan(for: Self.video(type: "video/quicktime", plays: false), offered: [Self.rules()], chosen: [])
        let target = try #require(plan.target)
        #expect((target.width, target.height) == (1920, 1080))
        #expect(target.maxBytes == 1 << 30, "what the one platform takes")
    }

    @Test func theNarrowestPlatformOfferedSetsTheSizeEvenWhenNotChosen() throws {
        let offered = [Self.rules(), Self.rules(width: 4096), Self.rules(width: 1920)]
        let wide = try #require(VideoPlan(for: Self.video(3840, 2160), offered: offered, chosen: [Self.rules()]).target)
        #expect((wide.width, wide.height) == (1920, 1080))
        // Upright, the long side is held too: 1920 by 3413 is more than many phones decode.
        let tall = try #require(VideoPlan(for: Self.video(2160, 3840), offered: offered, chosen: []).target)
        #expect((tall.width, tall.height) == (1080, 1920))
    }

    @Test func aChosenPlatformsFileLimitSetsTheBitrate() throws {
        let discord = Self.rules(bytes: 20 << 20)
        let target = try #require(VideoPlan(for: Self.video(bytes: 200 << 20), offered: [discord], chosen: [discord]).target)
        #expect(target.maxBytes == 20 << 20)
        #expect(Double(target.videoBitsPerSecond + VideoTarget.audioBitsPerSecond) * 60 / 8 < Double(20 << 20))
        #expect(target.width % 2 == 0 && target.height % 2 == 0)
    }

    @Test func aFileLimitNobodyChoseIsIgnored() {
        #expect(VideoPlan(for: Self.video(bytes: 200 << 20), offered: [Self.rules(bytes: 20 << 20), Self.rules()], chosen: []) == .keep)
    }

    /// The server reserves no upload that every platform would refuse. With Discord alone set up,
    /// that is anything over its 20 MB, whether or not its stamp is chosen yet.
    @Test func aFileNoPlatformTakesIsMadeToFitTheMostGenerous() throws {
        let offered = [Self.rules(bytes: 20 << 20), Self.rules(bytes: 50 << 20), Self.rules(bytes: 900 << 20, types: ["image/jpeg"])]
        #expect(try #require(VideoPlan(for: Self.video(bytes: 200 << 20), offered: offered, chosen: []).target).maxBytes == 50 << 20)
        #expect(try #require(VideoPlan(for: Self.video(bytes: 200 << 20), offered: offered, chosen: [offered[0]]).target).maxBytes == 20 << 20)
    }

    @Test func otherFilesCountTowardsATotal() throws {
        let rules = Self.rules(total: 50 << 20)
        #expect(VideoPlan(for: Self.video(bytes: 40 << 20), offered: [rules], chosen: [rules], otherBytes: 5 << 20) == .keep)
        let target = try #require(VideoPlan(for: Self.video(bytes: 40 << 20), offered: [rules], chosen: [rules], otherBytes: 20 << 20).target)
        #expect(target.maxBytes == 30 << 20)
    }

    /// An hour in 20 MB would be unwatchable: it is left for the stamp to refuse.
    @Test func aVideoTooLongForTheLimitIsNotRuinedTryingToFit() {
        let rules = Self.rules(bytes: 20 << 20)
        #expect(VideoPlan(for: Self.video(seconds: 3600, bytes: 900 << 20), offered: [rules], chosen: [rules]) == .keep)
    }

    /// Out of reach for the chosen stamp, but the other platforms can still have it.
    @Test func aLimitOutOfReachLeavesTheRoomiestPlatforms() throws {
        let small = Self.rules(bytes: 20 << 20), roomy = Self.rules(bytes: 500 << 20)
        let target = try #require(VideoPlan(for: Self.video(seconds: 3600, bytes: 900 << 20), offered: [small, roomy], chosen: [small]).target)
        #expect(target.maxBytes == 500 << 20)
    }

    /// A low bitrate at full size is blocks; fewer pixels look better.
    @Test func aTightLimitAlsoTakesPixels() throws {
        let rules = Self.rules(bytes: 20 << 20)
        let target = try #require(VideoPlan(for: Self.video(seconds: 240, bytes: 400 << 20), offered: [rules], chosen: [rules]).target)
        #expect(target.width < 1280)
        #expect(abs(Double(target.width) / Double(target.height) - 16.0 / 9) < 0.02, "the shape is kept")
    }

    @Test func aFileThatCouldNotBeReadIsLeftAlone() {
        let unread = VideoSource(contentType: "video/quicktime", size: 10, facts: .init(), frameRate: 0, playsEverywhere: false)
        #expect(VideoPlan(for: unread, offered: [Self.rules(width: 1)], chosen: []) == .keep)
    }
}
