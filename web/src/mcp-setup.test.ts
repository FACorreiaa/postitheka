import { describe, expect, it } from "vitest";
import { mcpUrl, museMessage } from "./mcp-setup";

describe("museMessage", () => {
  const url = mcpUrl("https://postitheka.facorreia.com");

  it("points at the MCP endpoint", () => {
    expect(url).toBe("https://postitheka.facorreia.com/v1/mcp");
    expect(mcpUrl("http://localhost:5173/")).toBe("http://localhost:5173/v1/mcp");
  });

  it("names the app and the URL, and sends the key to the secure prompt", () => {
    const message = museMessage(url);
    expect(message).toContain(url);
    expect(message).toContain("Postitheka");
    expect(message).toContain("secure credential prompt");
    expect(message).toContain('"Authorization: Bearer <key>"');
  });

  it("never holds a key", () => {
    const message = museMessage(url);
    expect(message).not.toContain("pst_mcp_");
    expect(message).not.toContain("pk_");
  });
});
