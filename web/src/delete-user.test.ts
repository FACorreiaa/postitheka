import { afterEach, describe, expect, it, vi } from "vitest";

// Node has no page for the client's relative URLs to resolve against.
class PageRequest extends Request {
  constructor(input: string, init?: RequestInit) {
    super(new URL(input, "https://postitheka.test"), init);
  }
}

/** Runs deleteUser against one answer. The API client keeps the fetch it finds when its module
 * loads, so the stubs go in first and the module is loaded fresh each time. */
async function run(respond: () => Promise<Response>) {
  const sent: string[] = [];
  vi.stubGlobal("Request", PageRequest);
  vi.stubGlobal("fetch", (request: Request) => {
    sent.push(`${request.method} ${new URL(request.url).pathname}`);
    return respond();
  });
  vi.resetModules();
  const { deleteUser, NOT_CONFIRMED } = await import("./delete-user");
  return { message: await deleteUser(), sent, NOT_CONFIRMED };
}

describe("deleteUser", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("asks the server to delete the signed-in user", async () => {
    const { message, sent } = await run(async () => new Response(null, { status: 204 }));
    expect(message).toBe("");
    expect(sent).toEqual(["DELETE /v1/user"]);
  });

  // A 500 from the server, a 504 from the proxy in front of it, or no answer at all: none of them
  // says whether the account is gone, so neither does the message.
  it.each([
    ["the server fails", async () => Response.json({ message: "internal error" }, { status: 500 })],
    ["the proxy gives up", async () => new Response("Gateway Timeout", { status: 504 })],
    ["no answer comes", () => Promise.reject(new TypeError("Failed to fetch"))],
  ])("does not claim to know what happened when %s", async (_, respond) => {
    const { message, sent, NOT_CONFIRMED } = await run(respond);
    expect(sent).toHaveLength(1);
    expect(message).toBe(NOT_CONFIRMED);
  });

  it("treats a token that no longer works as deleted: an earlier try got through", async () => {
    const { message, sent } = await run(async () => Response.json({ message: "unknown token" }, { status: 401 }));
    expect(sent).toHaveLength(1);
    expect(message).toBe("");
  });
});
