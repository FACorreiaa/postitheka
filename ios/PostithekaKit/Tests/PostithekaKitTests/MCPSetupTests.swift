import Foundation
import Testing
@testable import PostithekaKit

struct MCPSetupTests {
    let url = MCPSetup.url(base: URL(string: "https://postitheka.facorreia.com")!)

    @Test func theURLIsTheMCPEndpoint() {
        #expect(url.absoluteString == "https://postitheka.facorreia.com/v1/mcp")
    }

    @Test func theGuideIsTheStaticConnectPageOnTheSameServer() {
        let base = URL(string: "https://postitheka.facorreia.com")!
        #expect(MCPSetup.guideURL(base: base).absoluteString == "https://postitheka.facorreia.com/connect/?from=app")
    }

    @Test func theMessageNamesTheAppAndTheURLAndSendsTheKeyToTheSecurePrompt() {
        let message = MCPSetup.message(url: url)
        #expect(message.contains(url.absoluteString))
        #expect(message.contains("Postitheka"))
        #expect(message.contains("secure credential prompt"))
        #expect(message.contains(#""Authorization: Bearer <key>""#))
    }

    @Test func theMessageNeverHoldsAKey() {
        let message = MCPSetup.message(url: url)
        #expect(!message.contains("pst_mcp_"))
        #expect(!message.contains("pk_"))
    }

    @Test func keysAreListedCreatedAndRevoked() async throws {
        let key = #"{"id":"k1","name":"Muse","display_prefix":"pst_mcp_Ab3dE","scope":"draft","created_at":"2026-12-17T10:00:00Z"}"#
        let stub = StubTransport([(200, "[\(key)]"), (201, #"{"key":"pst_mcp_secret","agent_key":\#(key)}"#), (204, ""), (404, #"{"message":"gone"}"#)])
        let api = API(baseURL: URL(string: "http://localhost:8095")!, tokens: MemoryTokenStore("pk_test"), transport: stub)

        let keys = try await api.agentKeys()
        let created = try await api.createAgentKey(name: "Muse", scope: .draft)
        try await api.revokeAgentKey(id: "k1")
        try await api.revokeAgentKey(id: "k1")

        #expect(keys.map(\.scope) == [.draft])
        #expect(created.key == "pst_mcp_secret")
        #expect(stub.sent[1].body.contains(#""scope" : "draft""#))
        #expect(stub.sent[2].request.method == .delete)
        #expect(stub.sent[2].request.path == "/v1/agent-keys/k1")
    }
}
