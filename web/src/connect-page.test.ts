/// <reference types="node" />
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { mcpUrl, museMessage } from "./mcp-setup";

// The public guide (public/connect/) is static HTML, so it holds its own copy of the message.
// Settings links to it and the iOS app opens it: a copy that drifted would tell people to send
// Muse something the app no longer says.
const page = readFileSync(new URL("../public/connect/index.html", import.meta.url), "utf8");
const text = page.replaceAll("&lt;", "<").replaceAll("&gt;", ">");

describe("the connect guide", () => {
  const url = mcpUrl("https://postitheka.facorreia.com");

  it("holds the message the app shows, word for word", () => {
    expect(text).toContain(museMessage(url));
  });

  it("gives the generic client block and the safety line", () => {
    expect(text).toContain(url);
    expect(text).toContain("Authorization: Bearer <key>");
    expect(text).toContain("secure credential prompt, never into a chat");
  });

  it("holds no key and no tool count", () => {
    expect(text).not.toContain("pst_mcp_");
    expect(text).not.toContain("pk_");
    expect(text).not.toMatch(/\b\d+ tools\b/);
  });
});
