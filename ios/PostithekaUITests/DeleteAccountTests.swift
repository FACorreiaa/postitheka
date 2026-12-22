import XCTest

/// Deletes the signed-in account from Accounts (AUTH-003) against a local server: asked first,
/// kept when the answer is no, and back on the sign-in screen saying so when it is yes. It really
/// deletes the user, so it takes its own token, POSTITHEKA_DELETE_TOKEN (pass
/// TEST_RUNNER_POSTITHEKA_DELETE_TOKEN to xcodebuild), for a user with no accounts made for the
/// purpose; without one it skips. Run it signed, like FirstRunTests.
final class DeleteAccountTests: XCTestCase {
    @MainActor
    func testDeletingTheAccountSignsOut() throws {
        guard let token = ProcessInfo.processInfo.environment["POSTITHEKA_DELETE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_POSTITHEKA_DELETE_TOKEN to a local server token for a user to delete")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        let field = app.secureTextFields.firstMatch
        // Signed in already means another user's session, and this test would delete that user.
        XCTAssertTrue(field.waitForExistence(timeout: 10), "sign out first: this deletes whoever is signed in")
        field.tap()
        field.typeText(token)
        app.buttons["Sign in"].tap()

        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10), "the first run did not show")
        for _ in 0..<4 where !skip.isHittable { app.swipeUp() }
        skip.tap()

        app.tabBars.buttons["Accounts"].tap()
        let delete = app.buttons["Delete account"]
        for _ in 0..<6 where !(delete.exists && delete.isHittable) { app.swipeUp() }
        snapshot("1-delete-row")
        delete.tap()

        let alert = app.alerts["Delete your Postitheka account?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "it did not ask first")
        snapshot("2-asked")
        alert.buttons["Keep my account"].tap()
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "keeping the account left the screen")

        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete everything"].tap()
        XCTAssertTrue(app.staticTexts["Your account and everything in it is deleted."].waitForExistence(timeout: 20), "it did not say the account is deleted")
        XCTAssertTrue(field.exists, "not on the sign-in screen")
        snapshot("3-deleted")
    }

    /// What a person sees, keyboard included (see CLAUDE.md, traps).
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
