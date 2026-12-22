import Foundation
import Testing
@testable import PostithekaKit

struct APITests {
    let base = URL(string: "http://localhost:8095")!

    @Test func everyRequestCarriesTheCurrentToken() async throws {
        let stub = StubTransport([(200, "[]"), (200, "[]")])
        let tokens = MemoryTokenStore("pk_test")
        let api = API(baseURL: base, tokens: tokens, transport: stub)

        _ = try await api.accounts()
        tokens.write("pk_other")
        _ = try await api.accounts()

        #expect(stub.sent.map { $0.request.headerFields[.authorization] } == ["Bearer pk_test", "Bearer pk_other"])
    }

    @Test func publishSendsTheIdempotencyKey() async throws {
        let stub = StubTransport([(201, postJSON)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let outcome = try await api.publish(text: "hi", mediaIDs: [], accountIDs: ["a1"], scheduledAt: nil, idempotencyKey: "k1")

        guard case .created(let post) = outcome else { Issue.record("not created"); return }
        #expect(post.id == "p1")
        #expect(stub.sent[0].request.headerFields[.init("Idempotency-Key")!] == "k1")
        #expect(stub.sent[0].body.contains("\"account_ids\""))
    }

    @Test func aRejectedPostReturnsEveryIssue() async throws {
        let stub = StubTransport([(422, #"{"message":"rejected","issues":[{"account_id":"a1","platform":"discord","field":"text","message":"too long"},{"field":"Idempotency-Key","message":"reused"}]}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let outcome = try await api.publish(text: "hi", mediaIDs: [], accountIDs: ["a1"], scheduledAt: nil, idempotencyKey: "k1")

        guard case .rejected(let issues) = outcome else { Issue.record("not rejected"); return }
        #expect(issues.map(\.field) == ["text", "Idempotency-Key"])
    }

    /// The server's own format: Go's RFC 3339 with a fraction, and without
    /// one when it is zero.
    @Test func timestampsDecodeWithAndWithoutFractions() async throws {
        let stub = StubTransport([(200, """
        [{"created_at":"2026-10-23T00:15:18.429157+01:00","display_name":"a","id":"1","platform":"discord"},
         {"created_at":"2026-10-23T00:15:18+01:00","display_name":"b","id":"2","platform":"discord"}]
        """)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let accounts = try await api.accounts()

        #expect(accounts.count == 2)
        #expect(abs(accounts[0].created_at.timeIntervalSince(accounts[1].created_at) - 0.429157) < 0.001)
    }

    @Test func cancellingAPostDeletesIt() async throws {
        let stub = StubTransport([(204, ""), (404, #"{"message":"no such post"}"#), (409, #"{"message":"this post has started sending"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        try await api.cancel(postID: "p1")
        // Already gone is what was asked for.
        try await api.cancel(postID: "p1")
        await #expect(throws: APIError.message("this post has started sending")) { try await api.cancel(postID: "p1") }

        #expect(stub.sent[0].request.method == .delete)
        #expect(stub.sent[0].request.path == "/v1/posts/p1")
    }

    @Test func deletingTheUserAsksTheServerOnce() async throws {
        let stub = StubTransport([(204, "")])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        try await api.deleteUser()

        #expect(stub.sent.count == 1)
        #expect(stub.sent[0].request.method == .delete)
        #expect(stub.sent[0].request.path == "/v1/user")
    }

    /// The token goes with the user, so a refused one means an earlier try got through and its
    /// answer was lost.
    @Test func deletingAUserAlreadyGoneIsNotAnError() async throws {
        let stub = StubTransport([(401, #"{"message":"unknown token"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        try await api.deleteUser()
        #expect(stub.sent.count == 1)
    }

    /// None of these say whether the account is gone, so neither does the message.
    @Test func aDeletionWithoutAClearAnswerDoesNotClaimToKnow() async throws {
        let stub = StubTransport([(500, #"{"message":"internal error"}"#), (504, "")])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        await #expect(throws: API.deletionNotConfirmed) { try await api.deleteUser() }
        await #expect(throws: API.deletionNotConfirmed) { try await api.deleteUser() }
        stub.failNext = true
        await #expect(throws: API.deletionNotConfirmed) { try await api.deleteUser() }
    }

    @Test func reschedulingSendsTheNewTime() async throws {
        let stub = StubTransport([(200, postJSON), (409, #"{"message":"this post has started sending"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)
        let at = Date(timeIntervalSince1970: 1_800_000_000)

        let post = try await api.reschedule(postID: "p1", to: at)
        await #expect(throws: APIError.message("this post has started sending")) { _ = try await api.reschedule(postID: "p1", to: at) }

        #expect(post.id == "p1")
        #expect(stub.sent[0].request.method == .patch)
        #expect(stub.sent[0].request.path == "/v1/posts/p1")
        #expect(stub.sent[0].body.contains("2027-01-15T08"))
    }

    @Test func onlyAPostWithEveryTargetPendingIsUnsent() throws {
        func post(_ statuses: [String]) throws -> Post {
            let targets = statuses.enumerated().map { #"{"id":"t\#($0.offset)","platform":"discord","status":"\#($0.element)","interrupted":false}"# }
            let json = #"{"id":"p","text":"","media_ids":[],"scheduled_at":"2026-10-23T00:15:18Z","created_at":"2026-10-23T00:15:18Z","targets":[\#(targets.joined(separator: ","))]}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Post.self, from: Data(json.utf8))
        }
        #expect(try post(["pending", "pending"]).isUnsent)
        #expect(try !post(["pending", "published"]).isUnsent)
        #expect(try !post(["failed"]).isUnsent)
        #expect(try !post(["handing_off"]).isUnsent)
        #expect(try !post([]).isUnsent)
    }

    @Test func errorsAreTypedForTheApp() async {
        let stub = StubTransport([(401, #"{"message":"no"}"#), (400, #"{"message":"not a Discord webhook"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore(), transport: stub)

        await #expect(throws: APIError.unauthorized) { try await api.platforms() }
        await #expect(throws: APIError.message("not a Discord webhook")) {
            try await api.connectDiscord(webhookURL: "https://example.com", displayName: nil)
        }
        await #expect(throws: APIError.unreachable) { try await api.accounts() } // stub has nothing left
    }

    @Test func anUnreadableResponseIsNotCalledUnreachable() async {
        let stub = StubTransport([(200, #"[{"created_at":"yesterday","display_name":"a","id":"1","platform":"discord"}]"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        await #expect(throws: APIError.message("The server sent something this version of the app cannot read.")) {
            try await api.accounts()
        }
    }
}

struct ConnectTests {
    let base = URL(string: "http://localhost:8095")!

    @Test func startConnectAsksForTheIOSReturnAndGivesTheConsentPage() async throws {
        let stub = StubTransport([(200, #"{"authorize_url":"https://www.linkedin.com/oauth/v2/authorization?state=s"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let url = try await api.startConnect(platform: .linkedin)

        #expect(url.host() == "www.linkedin.com")
        #expect(stub.sent[0].request.path == "/v1/accounts/linkedin/connect")
        #expect(stub.sent[0].body.contains(#""client":"ios""#) || stub.sent[0].body.contains(#""client" : "ios""#))
    }

    @Test func aConsentPageThatIsNotHTTPSIsRefused() async {
        let stub = StubTransport([(200, #"{"authorize_url":"javascript:alert(1)"}"#)])
        let api = API(baseURL: base, tokens: MemoryTokenStore("pk_test"), transport: stub)
        await #expect(throws: APIError.self) { try await api.startConnect(platform: .linkedin) }
    }

    @Test func theCallbackSaysHowItEnded() {
        #expect(ConnectOutcome(callback: URL(string: "postitheka://connected?platform=linkedin")!) == .connected(.linkedin))
        guard case .failed(let cancelled) = ConnectOutcome(callback: URL(string: "postitheka://connected?error=cancelled")!) else {
            Issue.record("cancelled read as connected"); return
        }
        #expect(cancelled.contains("not granted"))
        guard case .failed = ConnectOutcome(callback: URL(string: "postitheka://connected?platform=myspace")!) else {
            Issue.record("an unknown platform read as connected"); return
        }
    }

    // OPS-002: the server refuses with 429 and a Retry-After. The app says how
    // long to wait instead of "The server answered 429."
    @Test func aRateLimitSaysHowLongToWait() async {
        let stub = StubTransport()
        stub.enqueue(429, #"{"message":"too many requests; wait and try again"}"#, headers: ["Retry-After": "42"])
        let api = API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub)

        await #expect(throws: APIError.message("Too many requests. Try again in 42 seconds.")) {
            _ = try await api.publish(text: "hello", mediaIDs: [], accountIDs: ["a1"], scheduledAt: nil, idempotencyKey: "k1")
        }

        stub.enqueue(429, #"{"message":"too many requests; wait and try again"}"#, headers: ["Retry-After": "1"])
        await #expect(throws: APIError.message("Too many requests. Try again in a second.")) {
            _ = try await api.reserveUpload(contentType: "image/png", size: 10)
        }
    }
}
