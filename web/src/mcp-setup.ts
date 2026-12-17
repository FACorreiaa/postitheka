// What a person needs to connect an AI assistant to Postitheka's MCP endpoint
// (MCP-001). The text is mirrored in the iOS kit (MCPSetup.swift); change both.

/** The MCP endpoint on the server this page came from. The web app is served by
 * the API itself (and Vite proxies /v1 in development), so the page's origin is
 * the API's. */
export function mcpUrl(origin: string): string {
  return `${origin.replace(/\/+$/, "")}/v1/mcp`;
}

/** What to send Muse. It has no form for a connector: it builds one when asked,
 * and keeps a key safe only when the key goes into its own credential prompt.
 * So the message says where the key goes and never holds one. The wording is
 * LuminaVault's, with only the name and URL changed. */
export function museMessage(url: string): string {
  return [
    `Create a custom connector named Postitheka. It is a remote MCP server using streamable HTTP at ${url}.`,
    'It needs the header "Authorization: Bearer <key>".',
    "Ask me for the key through your secure credential prompt, not in this chat.",
    "Then list its tools to check that it works.",
  ].join(" ");
}
