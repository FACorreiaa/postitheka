import { describe, expect, it } from "vitest";
import { parseDraftLink } from "./draft-link";

// As internal/mcp's composerURL writes it: base64url JSON without padding.
function encode(value: unknown): string {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

describe("parseDraftLink", () => {
  it("reads what create_draft wrote, emoji included", () => {
    const hash = `#draft=${encode({ v: 1, text: "Out now 🎉", first_comment: "#indie", account_ids: ["a1"], options: { a1: { title: "Hi" } } })}`;
    expect(parseDraftLink(hash)).toEqual({
      text: "Out now 🎉",
      firstComment: "#indie",
      accountIds: ["a1"],
      options: { a1: { title: "Hi" } },
    });
  });

  it("ignores anything else", () => {
    expect(parseDraftLink("")).toBeNull();
    expect(parseDraftLink("#other")).toBeNull();
    expect(parseDraftLink("#draft=not-base64!")).toBeNull();
    expect(parseDraftLink(`#draft=${encode({ v: 2, text: "x" })}`)).toBeNull();
  });
});
