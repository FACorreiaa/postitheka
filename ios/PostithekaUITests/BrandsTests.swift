import XCTest

/// Brands end to end (BRAND-001, BRAND-002) against a local server: name one on an account, give
/// it a default first comment, write under it, and find the post under it in Sent. Takes its own
/// token, POSTITHEKA_BRANDS_TOKEN (pass TEST_RUNNER_POSTITHEKA_BRANDS_TOKEN to xcodebuild), for a
/// user with two Discord accounts: "Khepri channel" with no brand and "Norviq channel" labelled
/// Norviq. The post is scheduled, so nothing is sent. Without a token it skips. Run it signed,
/// like FirstRunTests.
final class BrandsTests: XCTestCase {
    @MainActor
    func testABrandHoldsItsPostsAndItsFirstComment() throws {
        guard let token = ProcessInfo.processInfo.environment["POSTITHEKA_BRANDS_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_POSTITHEKA_BRANDS_TOKEN to a local server token")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        // This writes to whoever is signed in, so it starts from nobody.
        let field = app.secureTextFields.firstMatch
        if !field.waitForExistence(timeout: 5) { signOut(app) }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "not on the sign-in screen")
        field.tap()
        field.typeText(token)
        app.buttons["Sign in"].tap()

        // Name the brand on the account.
        XCTAssertTrue(app.tabBars.buttons["Accounts"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Accounts"].tap()
        let account = app.staticTexts["Khepri channel"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.swipeLeft()
        app.buttons["Brand"].firstMatch.tap()
        let naming = app.alerts["Brand"]
        XCTAssertTrue(naming.waitForExistence(timeout: 5))
        naming.textFields.firstMatch.typeText("Khepri")
        naming.buttons["Save"].tap()

        // Give it a first comment.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Khepri' AND label CONTAINS 'None'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the new brand is not listed with its defaults")
        snapshot("1-accounts")
        row.tap()
        let comment = commentField(app)
        XCTAssertTrue(comment.waitForExistence(timeout: 5))
        comment.tap()
        comment.typeText("#khepri")
        snapshot("2-default")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["First comment by brand"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '#khepri'")).firstMatch.waitForExistence(timeout: 5), "the default was not saved")

        // Write under it: its default shows, and the other brand's stamp does not.
        app.tabBars.buttons["Compose"].tap()
        choose("Khepri", in: app)
        // By its value: a field with text in it has no placeholder to find it by.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "value == '#khepri'")).firstMatch.exists, "the default is not in the composer")
        XCTAssertFalse(app.staticTexts["Norviq channel"].exists, "a stamp of another brand is on screen")
        app.staticTexts["Khepri channel"].firstMatch.tap()
        let schedule = app.switches["Schedule"]
        for _ in 0..<4 where !(schedule.exists && schedule.isHittable) { app.swipeUp() }
        schedule.switches.firstMatch.tap()
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == \"What's happening?\"")).firstMatch
        for _ in 0..<4 where !(text.exists && text.isHittable) { app.swipeDown() }
        text.tap()
        text.typeText("Written under Khepri")
        snapshot("3-composed")
        app.navigationBars.buttons["Schedule"].tap()

        // Sent: under All and under Khepri, not under Norviq.
        app.tabBars.buttons["Sent"].tap()
        let post = app.staticTexts["Written under Khepri"]
        XCTAssertTrue(post.waitForExistence(timeout: 10))
        snapshot("4-sent-all")
        choose("Norviq", in: app)
        XCTAssertTrue(app.staticTexts["Nothing written under Norviq yet"].waitForExistence(timeout: 10))
        XCTAssertFalse(post.exists, "Khepri's post is under Norviq")
        // The polling for the post just left is cancelled, which once showed as a server error.
        XCTAssertFalse(app.staticTexts["The server sent something this version of the app cannot read."].waitForExistence(timeout: 3))
        snapshot("5-sent-norviq")
        choose("Khepri", in: app)
        XCTAssertTrue(post.waitForExistence(timeout: 10))
        snapshot("6-sent-khepri")
        signOut(app)
    }

    @MainActor
    private func signOut(_ app: XCUIApplication) {
        app.tabBars.buttons["Accounts"].tap()
        let button = app.buttons["Sign out"]
        for _ in 0..<6 where !(button.exists && button.isHittable) { app.swipeUp() }
        button.tap()
    }

    @MainActor
    private func commentField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Hashtags and links'")).firstMatch
    }

    /// Picks from the Brand menu on screen.
    @MainActor
    private func choose(_ brand: String, in app: XCUIApplication) {
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Brand'")).firstMatch
        for _ in 0..<4 where !(picker.exists && picker.isHittable) { app.swipeUp() }
        picker.tap()
        let option = app.buttons[brand].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "\(brand) is not in the menu")
        option.tap()
    }

    /// What a person sees, keyboard included (see CLAUDE.md, traps).
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
