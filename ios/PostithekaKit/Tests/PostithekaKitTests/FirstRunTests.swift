import Foundation
import Testing
@testable import PostithekaKit

@MainActor
struct FirstRunTests {
    let defaults: UserDefaults
    let account = Account(id: "a1", platform: .discord, display_name: "#general", created_at: .now)

    init() {
        let suite = "FirstRunTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func notShownBeforeTheAccountsListArrives() {
        // A load that has not finished, or failed, never reaches observe.
        #expect(!FirstRun(defaults: defaults).isShown)
    }

    @Test func shownWhenTheListArrivesEmpty() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        #expect(firstRun.isShown)
    }

    @Test func notShownToSomeoneWithAnAccount() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [account])
        #expect(!firstRun.isShown)
    }

    @Test func getsOutOfTheWayTheMomentOneAccountExists() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.observe(accounts: [account])
        #expect(!firstRun.isShown)
    }

    @Test func doesNotComeBackWhenTheLastAccountIsDisconnected() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.observe(accounts: [account])
        firstRun.observe(accounts: [])
        #expect(!firstRun.isShown, "disconnecting stays in the tabs for the rest of the session")
    }

    @Test func skippingLandsInTheTabsAndIsKeptOnTheDevice() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.skip()
        #expect(!firstRun.isShown)

        let nextLaunch = FirstRun(defaults: defaults)
        nextLaunch.observe(accounts: [])
        #expect(!nextLaunch.isShown)
    }

    @Test func theComposerCanOpenItAgainAfterASkip() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.skip()
        firstRun.reopen()
        #expect(firstRun.isShown)
        #expect(!FirstRun(defaults: defaults).skipped)
    }

    @Test func theComposerCanOpenItAgainAfterTheLastAccountWasDisconnected() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [account])
        firstRun.observe(accounts: [])
        firstRun.reopen()
        #expect(firstRun.isShown)
    }

    @Test func signingOutClearsTheSkipAndWaitsForTheNextList() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.skip()
        firstRun.reset()
        #expect(!firstRun.isShown, "nothing is known about the next person until their list arrives")
        #expect(!FirstRun(defaults: defaults).skipped)
        firstRun.observe(accounts: [])
        #expect(firstRun.isShown)
    }

    @Test func pendingUntilTheFirstListArrives() {
        let firstRun = FirstRun(defaults: defaults)
        #expect(firstRun.isPending, "neither the tabs nor the first run before the list arrives")
        firstRun.observe(accounts: [])
        #expect(!firstRun.isPending)
        #expect(firstRun.isShown)
    }

    @Test func notPendingOnceAListWithAnAccountArrives() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [account])
        #expect(!firstRun.isPending)
        #expect(!firstRun.isShown)
    }

    @Test func aFailedFirstLoadFallsBackToTheTabs() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observeFailure()
        #expect(!firstRun.isPending)
        #expect(!firstRun.isShown)
        // A later refresh that arrives empty still shows it: the list is the server's truth.
        firstRun.observe(accounts: [])
        #expect(firstRun.isShown)
    }

    @Test func aFailedRefreshAfterTheListArrivedChangesNothing() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observe(accounts: [])
        firstRun.observeFailure()
        #expect(!firstRun.isPending)
        #expect(firstRun.isShown)
    }

    @Test func neverPendingAfterASkip() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.skip()
        #expect(!FirstRun(defaults: defaults).isPending, "the tabs come either way, so no wait")
        #expect(!firstRun.isPending)
    }

    @Test func signingOutWaitsAgainForTheNextPersonsList() {
        let firstRun = FirstRun(defaults: defaults)
        firstRun.observeFailure()
        firstRun.reset()
        #expect(firstRun.isPending)
    }
}
