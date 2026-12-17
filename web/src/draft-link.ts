// A post an AI assistant prepared with create_draft (MCP-001): the server
// checked it against every chosen destination and put it in the fragment of a
// link to this page, where the person reviews it and presses Publish. The
// fragment never reaches a server, so the text stays out of access logs.
// Shape: internal/mcp/tools.go, composerURL.

export interface DraftLink {
  text: string;
  firstComment: string;
  accountIds: string[];
  options: Record<string, Record<string, string>>;
}

const PREFIX = "#draft=";

/** The draft in a location hash, or null when there is none or it is not one. */
export function parseDraftLink(hash: string): DraftLink | null {
  if (!hash.startsWith(PREFIX)) return null;
  try {
    const b64 = hash.slice(PREFIX.length).replace(/-/g, "+").replace(/_/g, "/");
    const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
    const d: unknown = JSON.parse(new TextDecoder().decode(bytes));
    if (!isRecord(d) || d.v !== 1) return null;
    return {
      text: typeof d.text === "string" ? d.text : "",
      firstComment: typeof d.first_comment === "string" ? d.first_comment : "",
      accountIds: Array.isArray(d.account_ids) ? d.account_ids.filter((x): x is string => typeof x === "string") : [],
      options: isOptions(d.options) ? d.options : {},
    };
  } catch {
    return null;
  }
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return !!v && typeof v === "object" && !Array.isArray(v);
}

function isOptions(v: unknown): v is Record<string, Record<string, string>> {
  return isRecord(v) && Object.values(v).every((o) => isRecord(o) && Object.values(o).every((s) => typeof s === "string"));
}
