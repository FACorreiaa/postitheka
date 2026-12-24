import PostithekaKit
import UIKit

/// Converts videos in an app that can leave the screen half way (IOS-004). iOS takes the video
/// encoder from an app in the background, so a conversion it stopped starts again on return.
/// The upload after it needs none of this: the system carries that one.
struct ForegroundConverter: VideoConverting {
    private let converter = VideoConverter()

    func inspect(_ file: URL) async -> VideoSource? { await converter.inspect(file) }

    func convert(_ file: URL, by plan: VideoPlan, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> VideoSource {
        while true {
            do {
                return try await converter.convert(file, by: plan, to: output, progress: progress)
            } catch is ConversionInterrupted {
                await Self.onScreen()
                try Task.checkCancellation()
            }
        }
    }

    @MainActor private static func onScreen() async {
        // Listening before looking: a return between the two would otherwise be missed.
        let returns = NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map { _ in () }
        if UIApplication.shared.applicationState == .active { return }
        for await _ in returns { return }
    }
}

/// Runs `work` with the time iOS lends an app that has just left the screen, enough to finish a
/// short conversion and hand the upload to the system.
func finishingInBackground(_ work: () async -> Void) async {
    let app = UIApplication.shared
    var id = UIBackgroundTaskIdentifier.invalid
    let end = {
        guard id != .invalid else { return }
        app.endBackgroundTask(id)
        id = .invalid
    }
    // Ended when the time is up too, or iOS ends the app instead.
    id = app.beginBackgroundTask(withName: "Attach media") { end() }
    await work()
    end()
}
