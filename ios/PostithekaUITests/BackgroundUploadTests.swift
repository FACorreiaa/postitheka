import XCTest

/// A large video, off screen and back (IOS-004): attach it, leave the app while it uploads, and
/// find it uploaded on return; then choose a stamp it is too heavy for and have it made to fit.
///
/// The simulator does not suspend apps, so by itself this passes with an ordinary URLSession too. To
/// prove the upload does not need the app, freeze it while it is off screen, as a phone would:
/// `kill -STOP` its process after "Pressing Home button" shows in the log, `kill -CONT` it before
/// the time away is over. Done on 2026-12-24: an ordinary session came back with "The request timed
/// out", the background one had uploaded all 32 MB.
///
/// Needs a local server whose storage is slow enough for the upload to outlast the freeze, one video
/// in the simulator's library (`xcrun simctl addmedia`), and a token in POSTITHEKA_UPLOAD_TOKEN (pass
/// TEST_RUNNER_POSTITHEKA_UPLOAD_TOKEN to xcodebuild) for a user with one Discord account that has a
/// made-up webhook. The server must also offer a platform that takes bigger files (LinkedIn, with
/// made-up app values), or the video is made to fit Discord from the start. The post is scheduled an
/// hour ahead: stop the server before then, or it fails and the account needs reconnecting. Without
/// a token it skips. Run it signed, like FirstRunTests.
final class BackgroundUploadTests: XCTestCase {
    @MainActor
    func testAVideoUploadsWhileTheAppIsOffScreen() throws {
        let env = ProcessInfo.processInfo.environment
        guard let token = env["POSTITHEKA_UPLOAD_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_POSTITHEKA_UPLOAD_TOKEN to a local server token")
        }
        continueAfterFailure = false
        let away = env["POSTITHEKA_UPLOAD_AWAY"].flatMap(Double.init) ?? 90
        let account = env["POSTITHEKA_ACCOUNT"] ?? "UI test"

        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let field = app.secureTextFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText(token)
            app.buttons["Sign in"].tap()
        }

        let add = app.buttons["Add photos or videos"]
        XCTAssertTrue(add.waitForExistence(timeout: 15), "not in the composer")
        add.tap()
        let video = app.images.matching(NSPredicate(format: "label CONTAINS[c] 'video'")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 20), "no video in the simulator's library")
        video.tap()
        app.navigationBars.buttons["Add"].firstMatch.tap()

        let converting = app.descendants(matching: .any)["Converting"], uploading = app.descendants(matching: .any)["Uploading"]
        XCTAssertTrue(converting.waitForExistence(timeout: 20), "the video is not converted")
        snapshot("1-converting")
        XCTAssertTrue(uploading.waitForExistence(timeout: 90), "the upload did not start")
        snapshot("2-uploading")

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: away)
        app.activate()
        // Not a wait for the upload: it had to end while nobody was looking.
        XCTAssertTrue(uploading.waitForNonExistence(timeout: 3), "still uploading after \(away) seconds away")
        snapshot("3-back")

        // Only now is it known where the post goes.
        let fit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Make the video fit'")).firstMatch
        XCTAssertFalse(fit.exists, "offered before any stamp was chosen")
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", account)).firstMatch.tap()
        XCTAssertFalse(app.staticTexts["Remove the file that failed to upload."].waitForExistence(timeout: 1), "the upload failed")
        XCTAssertTrue(fit.waitForExistence(timeout: 5), "the video is not offered a smaller copy")
        snapshot("4-too-heavy")
        fit.tap()
        XCTAssertTrue(uploading.waitForExistence(timeout: 90))
        XCTAssertTrue(uploading.waitForNonExistence(timeout: 120))
        XCTAssertFalse(fit.exists, "still too heavy")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'is over'")).firstMatch.exists)

        // The server checks the file in storage against what was declared, so this proves the upload.
        let schedule = app.switches["Schedule"]
        for _ in 0..<4 where !(schedule.exists && schedule.isHittable) { app.swipeUp() }
        let send = app.navigationBars.buttons["Schedule"]
        // A tap while the list still bounces from the swipe is lost.
        for _ in 0..<3 where !send.exists {
            schedule.switches.firstMatch.tap()
            _ = send.waitForExistence(timeout: 5)
        }
        snapshot("5-ready")
        XCTAssertTrue(send.exists && send.isEnabled)
        send.tap()
        XCTAssertTrue(app.staticTexts["Write something or add a photo or video."].waitForExistence(timeout: 20), "the post was not taken")
        snapshot("6-scheduled")
    }

    @MainActor
    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
