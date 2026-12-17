import Foundation
import PostithekaAPI

public typealias AgentKey = Components.Schemas.AgentKey
public typealias AgentKeyScope = Components.Schemas.AgentKeyScope
public typealias CreatedAgentKey = Components.Schemas.CreatedAgentKey

/// What a person needs to connect an AI assistant to Postitheka (MCP-001).
/// Mirrors `web/src/mcp-setup.ts`; change both.
public enum MCPSetup {
    /// The MCP endpoint on the server this build talks to (`API_BASE_URL`).
    public static func url(base: URL) -> URL {
        base.appending(path: "v1/mcp")
    }

    /// The public guide on the same server (`web/public/connect/`): what an
    /// assistant can do and how to connect one, for "Learn more". Static, so it
    /// opens without signing in. The trailing slash is the page itself; without
    /// it the server answers with a redirect first. `from=app` marks a visit
    /// from the app, like every app guide link: a guide page shows no pricing
    /// link when opened that way (App Store 3.1.1).
    public static func guideURL(base: URL) -> URL {
        base.appending(path: "connect/").appending(queryItems: [URLQueryItem(name: "from", value: "app")])
    }

    /// The message an assistant is sent to build its own connector. It holds
    /// the URL and says where the key goes; it never holds a key, so it is safe
    /// to share to another device.
    public static func message(url: URL) -> String {
        [
            "Create a custom connector named Postitheka. It is a remote MCP server using streamable HTTP at \(url.absoluteString).",
            #"It needs the header "Authorization: Bearer <key>"."#,
            "Ask me for the key through your secure credential prompt, not in this chat.",
            "Then list its tools to check that it works.",
        ].joined(separator: " ")
    }

    public static let safetyLine = "Paste your key only into your assistant’s secure credential prompt, never into a chat."
}

extension AgentKeyScope {
    public var label: String {
        switch self {
        case .read: "Read only"
        case .draft: "Read and prepare posts"
        case .publish: "Read, prepare and publish"
        }
    }
}
