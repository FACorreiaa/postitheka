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

  it("reads a link the Go server made (internal/mcp composerURL, local run 2026-12-17)", () => {
    const hash =
      "#draft=eyJ2IjoxLCJ0ZXh0IjoiSGVsbG8gZnJvbSBhbiBhc3Npc3RhbnQiLCJmaXJzdF9jb21tZW50IjoiI3Bvc3RpdGhla2EiLCJhY2NvdW50X2lkcyI6WyJkYzgzZDI3NC1hYmIxLTRhZGYtOTY0Yy1iNzUxOWI1ZjU1NjciXX0";
    expect(parseDraftLink(hash)).toEqual({
      text: "Hello from an assistant",
      firstComment: "#postitheka",
      accountIds: ["dc83d274-abb1-4adf-964c-b7519b5f5567"],
      options: {},
    });
  });

  it("ignores anything else", () => {
    expect(parseDraftLink("")).toBeNull();
    expect(parseDraftLink("#other")).toBeNull();
    expect(parseDraftLink("#draft=not-base64!")).toBeNull();
    expect(parseDraftLink(`#draft=${encode({ v: 2, text: "x" })}`)).toBeNull();
  });
});
