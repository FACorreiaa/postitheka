import XCTest

/// Shares from the Photos app itself (IOS-005): one photo while the app is open, then a photo and a
/// video while it is not running, found attached in the composer when it is opened. Needs a local
/// server, and a token in POSTITHEKA_SHARE_TOKEN (pass TEST_RUNNER_POSTITHEKA_SHARE_TOKEN to
/// xcodebuild) for a user with an account; without one it skips. A new simulator has photos to
/// share; add one video (`xcrun simctl addmedia`). Run it signed, like FirstRunTests: an unsigned
/// build has no app group to pass files through.
final class ShareExtensionTests: XCTestCase {
    @MainActor private var photos: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow") }

    @MainActor
    func testPhotosSharedToTheAppAreAttached() throws {
        guard let token = ProcessInfo.processInfo.environment["POSTITHEKA_SHARE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_POSTITHEKA_SHARE_TOKEN to a local server token")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let field = app.secureTextFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText(token)
            app.buttons["Sign in"].tap()
        }
        XCTAssertTrue(app.buttons["Add photos or videos"].waitForExistence(timeout: 15), "not in the composer")
        XCTAssertFalse(app.buttons["Remove"].exists, "something is attached already")
        app.tabBars.buttons["Sent"].tap() // coming back must lead to the composer

        openLibrary()
        snapshot("1-photos")
        let first = photos.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), "no photos in the simulator's library")
        // The first launch asks about notifications, and closing that alert can use up the tap.
        for _ in 0..<3 where !photos.buttons["Share"].exists {
            first.tap()
            _ = photos.buttons["Share"].waitForExistence(timeout: 8)
        }
        share()
        XCTAssertTrue(photos.staticTexts["Added to Postitheka"].waitForExistence(timeout: 60), "the photo was not copied")
        snapshot("3-added")
        photos.buttons["Done"].tap()

        app.activate()
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 10), "the photo is not in the composer")
        XCTAssertTrue(app.descendants(matching: .any)["Uploading"].waitForNonExistence(timeout: 30))
        XCTAssertEqual(app.buttons.matching(identifier: "Remove").count, 1)
        snapshot("4-attached")

        // Seen once: leaving and coming back must not attach it again.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertFalse(app.buttons.matching(identifier: "Remove").element(boundBy: 1).waitForExistence(timeout: 3), "attached twice")

        // Not running: starting it clears an old draft's files, which must not include these.
        app.terminate()
        openLibrary()
        photos.buttons["Select"].firstMatch.tap()
        let grid = photos.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'"))
        let video = grid.matching(NSPredicate(format: "label CONTAINS[c] 'video'")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 10), "no video in the simulator's library")
        video.tap()
        grid.matching(NSPredicate(format: "label BEGINSWITH[c] 'photo'")).firstMatch.tap()
        share()
        XCTAssertTrue(photos.staticTexts["2 files added to Postitheka"].waitForExistence(timeout: 120), "the two were not copied")
        photos.buttons["Done"].tap()
        app.launch()
        XCTAssertTrue(app.buttons.matching(identifier: "Remove").element(boundBy: 1).waitForExistence(timeout: 90), "the two files are not in the composer")
        XCTAssertTrue(app.descendants(matching: .any)["Uploading"].waitForNonExistence(timeout: 90))
        snapshot("5-two-attached")
    }

    /// Photos on its grid: it reopens on the photo it last showed.
    @MainActor
    private func openLibrary() {
        photos.terminate()
        photos.launch()
        for name in ["Continue", "Not Now", "OK", "BackButton"] where photos.buttons[name].waitForExistence(timeout: 2) {
            photos.buttons[name].tap()
        }
    }

    @MainActor
    private func share() {
        photos.buttons["Share"].firstMatch.tap()
        let ours = photos.cells["Postitheka"].firstMatch
        _ = ours.waitForExistence(timeout: 15)
        snapshot("2-share-sheet")
        XCTAssertTrue(ours.exists, "Postitheka is not in the share sheet")
        ours.tap()
    }

    @MainActor
    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
