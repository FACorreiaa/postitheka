import Foundation
import Testing
@testable import PostithekaKit

// The same cases as the web app's brands.test.ts: change one, change both.
@MainActor
struct BrandsTests {
    static func account(_ id: String, _ brand: String? = nil) -> Account {
        Account(id: id, platform: .discord, display_name: id, brand: brand, created_at: .now)
    }

    let accounts = [account("1", "norviq"), account("2", "Aaru"), account("3"), account("4", "Aaru")]

    @Test func eachBrandIsListedOnceAlphabeticallyWhateverItsCase() {
        #expect(brands(of: accounts) == ["Aaru", "norviq"])
        #expect(brands(of: [Self.account("1")]).isEmpty)
    }

    @Test func allShowsEveryAccountAndABrandOnlyItsOwn() {
        #expect(accounts.filter(BrandFilter.all.matches).map(\.id) == ["1", "2", "3", "4"])
        #expect(accounts.filter(BrandFilter.brand("Aaru").matches).map(\.id) == ["2", "4"])
    }

    @Test func aBrandThatIsGoneFallsBackToAll() {
        #expect(BrandFilter.brand("Loci").resolved(for: accounts) == .all)
        #expect(BrandFilter.brand("Aaru").resolved(for: accounts) == .brand("Aaru"))
    }

    @Test func aStampHiddenByTheBrandFilterIsNotPublishedTo() {
        let c = Composer(api: API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: StubTransport()))
        c.accounts = accounts
        c.selected = ["1", "2"]
        #expect(c.chosen.map(\.id) == ["1", "2"])

        c.brandChoice = .brand("Aaru")
        #expect(c.shown.map(\.id) == ["2", "4"])
        #expect(c.chosen.map(\.id) == ["2"], "norviq's stamp is off screen, so it is not a destination")
    }

    @Test func anAccountThatNeedsReconnectingIsNotPublishedTo() {
        let c = Composer(api: API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: StubTransport()))
        let stale = Account(id: "9", platform: .linkedin, display_name: "Ada", created_at: .now, needs_reconnect: true)
        c.accounts = accounts + [stale]

        c.toggle(stale)
        #expect(c.selected.isEmpty, "its stamp cannot be chosen")

        // Chosen while it still worked, refused since.
        c.selected = ["2", "9"]
        #expect(c.chosen.map(\.id) == ["2"])
        #expect(!Self.account("1").needsReconnect)
    }

    @Test func settingABrandSendsItAndReturnsTheAccount() async throws {
        let stub = StubTransport([(200, ##"{"id":"a1","platform":"discord","display_name":"#general","brand":"Aaru","created_at":"2026-11-14T10:00:00Z"}"##)])
        let api = API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let updated = try await api.setBrand(accountID: "a1", brand: "Aaru")

        #expect(updated.brand == "Aaru")
        #expect(stub.sent[0].request.method == .patch)
        #expect(stub.sent[0].request.path == "/v1/accounts/a1")
        // Decoded, not matched as text: the client pretty-prints its JSON.
        let sent = try JSONDecoder().decode([String: String].self, from: Data(stub.sent[0].body.utf8))
        #expect(sent == ["brand": "Aaru"])
    }

    // MARK: BRAND-002

    func composer(_ stub: StubTransport = StubTransport()) -> Composer {
        let c = Composer(api: API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub))
        c.accounts = accounts
        c.brandRecords = [BrandRecord(id: "b1", name: "Aaru", default_first_comment: "#aaru"), BrandRecord(id: "b2", name: "norviq")]
        return c
    }

    @Test func aBrandsDefaultFillsInWhileThePersonHasWrittenNone() {
        let c = composer()
        #expect(c.firstComment.isEmpty, "nothing under All")
        c.brandChoice = .brand("Aaru")
        #expect(c.firstComment == "#aaru")
        #expect(c.draft.comment == "#aaru", "checked against the platforms like one typed")
        c.brandChoice = .brand("norviq")
        #expect(c.firstComment.isEmpty, "norviq has none")
    }

    @Test func theDefaultNeverReplacesWhatWasWritten() {
        let c = composer()
        c.brandChoice = .brand("Aaru")
        c.firstComment = "#mine"
        c.brandChoice = .brand("norviq")
        #expect(c.firstComment == "#mine")
    }

    @Test func aClearedCommentStaysClearedUntilAnotherBrandIsChosen() {
        let c = composer()
        c.brandChoice = .brand("Aaru")
        c.firstComment = ""
        #expect(c.firstComment.isEmpty)
        c.brandChoice = .brand("norviq")
        c.brandChoice = .brand("Aaru")
        #expect(c.firstComment == "#aaru")
    }

    // A text field writes its value back when it gains focus.
    @Test func writingTheDefaultBackIsNotTypingIt() {
        let c = composer()
        c.brandChoice = .brand("Aaru")
        c.firstComment = "#aaru"
        c.brandChoice = .brand("norviq")
        #expect(c.firstComment.isEmpty, "Aaru's hashtags went to norviq")
    }

    @Test func publishingSendsTheBrandAndTheCommentThenOffersTheDefaultAgain() async throws {
        let stub = StubTransport([(201, postJSON)])
        let c = composer(stub)
        c.brandChoice = .brand("Aaru")
        c.selected = ["2"]
        c.text = "hello"
        c.firstComment = "#once"
        #expect(await c.publish() != nil)

        let sent = try #require(try JSONSerialization.jsonObject(with: Data(stub.sent[0].body.utf8)) as? [String: Any])
        #expect(sent["brand"] as? String == "Aaru")
        #expect(sent["first_comment"] as? String == "#once")
        #expect(c.firstComment == "#aaru")
    }

    @Test func publishingUnderAllSendsNoBrand() async throws {
        let stub = StubTransport([(201, postJSON)])
        let c = composer(stub)
        c.selected = ["2"]
        c.text = "hello"
        _ = await c.publish()
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(stub.sent[0].body.utf8)) as? [String: Any])
        #expect(sent["brand"] == nil)
    }

    @Test func theSamePostUnderAnotherBrandGetsANewKey() {
        let c = composer()
        c.text = "hello"
        c.firstComment = "#same"
        let first = c.idempotencyKey(mediaIDs: [], accountIDs: ["2"])
        #expect(c.idempotencyKey(mediaIDs: [], accountIDs: ["2"]) == first)
        c.brandChoice = .brand("Aaru")
        #expect(c.idempotencyKey(mediaIDs: [], accountIDs: ["2"]) != first)
    }

    @Test func sentAsksTheServerForOneBrandsPosts() async throws {
        let stub = StubTransport([(200, "[]"), (200, "[]")])
        let api = API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub)
        _ = try await api.posts(under: .brand("R&D"))
        _ = try await api.posts()
        #expect(stub.sent[0].request.path == "/v1/posts?limit=20&brand=R%26D")
        #expect(stub.sent[1].request.path == "/v1/posts?limit=20")
    }

    @Test func aPostIsFiledUnderItsOwnBrandAndUnderAll() {
        let post = Post(id: "p", text: "", brand: "Aaru", media_ids: [], scheduled_at: .now, created_at: .now, targets: [])
        #expect(BrandFilter.all.files(post))
        #expect(BrandFilter.brand("Aaru").files(post))
        #expect(!BrandFilter.brand("aaru").files(post))
    }

    @Test func aBrandsDefaultIsSavedByItsID() async throws {
        let stub = StubTransport([(200, ##"[{"id":"b1","name":"Aaru"}]"##), (200, ##"{"id":"b1","name":"Aaru","default_first_comment":"#aaru"}"##), (404, #"{"message":"no such brand"}"#)])
        let api = API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub)
        #expect(try await api.brands().map(\.name) == ["Aaru"])
        #expect(try await api.setDefaultFirstComment(brandID: "b1", to: "#aaru").default_first_comment == "#aaru")
        #expect(stub.sent[1].request.method == .patch)
        #expect(stub.sent[1].request.path == "/v1/brands/b1")
        await #expect(throws: APIError.message("no such brand")) { try await api.setDefaultFirstComment(brandID: "b9", to: "") }
    }
}
