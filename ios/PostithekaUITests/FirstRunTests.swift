import XCTest

/// The first run (ONB-001) against a local server, signed in as a user with no accounts: it shows
/// instead of the tabs, Skip for now lands in them, and the composer's empty state opens it again.
/// Needs a token for such a user in POSTITHEKA_EMPTY_TOKEN (pass
/// TEST_RUNNER_POSTITHEKA_EMPTY_TOKEN to xcodebuild); without one it skips. A local test token,
/// never committed. Run it signed (no CODE_SIGNING_ALLOWED=NO): built unsigned, the server
/// refused the token at sign-in, most likely because the app could not keep it in the Keychain.
final class FirstRunTests: XCTestCase {
    @MainActor
    func testFirstRunWithNoAccounts() throws {
        guard let token = ProcessInfo.processInfo.environment["POSTITHEKA_EMPTY_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_POSTITHEKA_EMPTY_TOKEN to a local server token for a user with no accounts")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        let field = app.secureTextFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText(token)
            app.buttons["Sign in"].tap()
        }

        let heading = app.staticTexts["Where should your posts go?"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), "the first run did not show")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tabs show behind the first run")
        XCTAssertTrue(app.buttons["Connect a Discord channel"].exists)
        snapshot("1-first-run")

        app.swipeUp()
        snapshot("2-first-run-scrolled")
        app.buttons["Skip for now"].tap()
        XCTAssertTrue(app.tabBars.buttons["Compose"].waitForExistence(timeout: 5), "Skip for now did not land in the tabs")
        snapshot("3-composer-after-skip")

        let choose = app.buttons["Choose a destination"]
        for _ in 0..<4 where !choose.isHittable { app.swipeUp() }
        snapshot("4-composer-empty-state")
        choose.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "the composer did not open the first run again")
    }

    /// What a person sees, keyboard included (see CLAUDE.md, traps).
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
