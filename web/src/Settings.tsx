import { useCallback, useEffect, useRef, useState } from "react";
import { api, messageOf } from "./api";
import { mcpUrl, museMessage } from "./mcp-setup";
import type { components } from "./schema";
import "./Settings.css";

type AgentKey = components["schemas"]["AgentKey"];

// Here rather than in mcp-setup.ts, which the entry imports: Settings is its own chunk.
const SAFETY_LINE = "Paste your key only into your assistant’s secure credential prompt, never into a chat.";

type Scope = "read" | "draft" | "publish";

const scopeLabels: Record<Scope, string> = {
  read: "Read only",
  draft: "Read and prepare posts",
  publish: "Read, prepare and publish",
};

interface Props {
  onClose: () => void;
}

/** Settings (MCP-001), titled "Connect your AI assistant": what an assistant
 * can do here, keys for it, and how to connect Muse. The first settings screen; a dialog like Accounts, since the app has no routes.
 *
 * Loaded on first open (App.tsx imports it lazily), so it costs the entry
 * nothing: it mounts when opened, opens itself, and is unmounted on close,
 * which also drops a key shown once. */
export default function Settings({ onClose }: Props) {
  const ref = useRef<HTMLDialogElement>(null);
  const url = mcpUrl(window.location.origin);
  const message = museMessage(url);
  const [keys, setKeys] = useState<AgentKey[] | null>(null);
  const [name, setName] = useState("");
  const [prepare, setPrepare] = useState(true);
  // Never on by default: a key that can publish posts without anyone pressing
  // Publish is chosen, not inherited.
  const [publish, setPublish] = useState(false);
  const [issued, setIssued] = useState<{ key: string; name: string } | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState("");

  const load = useCallback(async () => {
    const { data, error: err } = await api.GET("/v1/agent-keys");
    if (data) setKeys(data);
    else setError(messageOf(err));
  }, []);

  useEffect(() => {
    ref.current?.showModal();
    // oxlint-disable-next-line react/set-state-in-effect -- the first fetch; state is set after the await
    void load();
  }, [load]);

  const scope: Scope = publish ? "publish" : prepare ? "draft" : "read";

  async function create(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    const { data, error: err } = await api.POST("/v1/agent-keys", { body: { name: name.trim(), scope } });
    setBusy(false);
    if (!data) {
      setError(messageOf(err));
      return;
    }
    setIssued({ key: data.key, name: data.agent_key.name });
    setName("");
    setPublish(false);
    await load();
  }

  async function revoke(k: AgentKey) {
    const { error: err } = await api.DELETE("/v1/agent-keys/{agentKeyId}", { params: { path: { agentKeyId: k.id } } });
    if (err) setError(messageOf(err));
    await load();
  }

  async function copy(text: string, what: string) {
    try {
      await navigator.clipboard.writeText(text);
      setCopied(what);
    } catch {
      setCopied("");
      setError("Could not copy. Select the text and copy it yourself.");
    }
  }

  return (
    <dialog ref={ref} className="accounts settings" aria-labelledby="settings-h" onClose={onClose}>
      <header>
        <h2 id="settings-h">Connect your AI assistant</h2>
        <form method="dialog">
          <button className="quiet" aria-label="Close">
            Done
          </button>
        </form>
      </header>
      <p className="settings-lede">Track your posts and draft new ones from Muse or any MCP assistant.</p>

      <section className="connect examples" aria-labelledby="examples-h">
        <h3 id="examples-h">What can it do?</h3>
        {/* Each example is one the default key (read and prepare) can answer, with the
            internal/mcp tool that answers it. Publishing is left out on purpose: it needs a
            key made to publish, which is off unless chosen. */}
        <ul>
          {/* list_posts, get_post */}
          <li>“Did yesterday’s post go out everywhere?”</li>
          {/* check_post, against the accounts list_accounts returns; nothing is stored */}
          <li>“Is this short enough for my X and LinkedIn accounts?”</li>
          {/* create_draft: stores nothing, returns a composer link */}
          <li>“Draft a post about Friday’s launch.” It drafts a post you finish in Postitheka.</li>
        </ul>
        <p className="help">
          {/* A static page outside the app (web/public/connect/), like the privacy and terms pages. */}
          <a href="/connect/" target="_blank" rel="noopener">
            Full guide
          </a>
        </p>
      </section>

      <h3 className="api-h">Connections and API access</h3>

      <section className="connect muse">
        <h3>Connect Muse</h3>
        <p className="help">Muse builds the connection itself when you ask it to. It needs a key.</p>
        <ol>
          <li>Create a key below, named Muse, and copy it.</li>
          <li>
            Send this to Muse.
            <pre className="setup-message">{message}</pre>
            <button type="button" className="secondary" onClick={() => void copy(message, "message")}>
              {copied === "message" ? "Copied" : "Copy message"}
            </button>
          </li>
          <li>Enter the key only in the secure prompt Muse opens, never in the chat.</li>
        </ol>
        <p className="help">
          Any other MCP client: streamable HTTP at <code>{url}</code> with the header{" "}
          <code>Authorization: Bearer &lt;key&gt;</code>.
        </p>
        <p className="notice">{SAFETY_LINE}</p>
      </section>

      {issued && (
        <section className="connect issued" aria-live="polite">
          <h3>Your key for {issued.name}, shown once</h3>
          <p className="help">Copy it now. Postitheka will not show it again; if you lose it, revoke it and create another.</p>
          <code className="key">{issued.key}</code>
          <button type="button" className="secondary" onClick={() => void copy(issued.key, "key")}>
            {copied === "key" ? "Copied" : "Copy key"}
          </button>
          <p className="notice">{SAFETY_LINE}</p>
        </section>
      )}

      <form className="connect" onSubmit={create}>
        <h3>New key for an AI assistant</h3>
        <label htmlFor="agent-key-name">Name</label>
        <input
          id="agent-key-name"
          required
          maxLength={60}
          placeholder="Muse"
          value={name}
          onChange={(e) => setName(e.target.value)}
        />
        <label className="check">
          <input type="checkbox" checked={prepare || publish} disabled={publish} onChange={(e) => setPrepare(e.target.checked)} />
          Let it check posts and prepare them for me to publish
        </label>
        <label className="check">
          <input type="checkbox" checked={publish} onChange={(e) => setPublish(e.target.checked)} />
          Let it publish posts without me
        </label>
        {publish && (
          <p className="error" role="note">
            With this key, an assistant can post to every connected account without you pressing Publish. A post cannot
            be taken back from a platform here. Leave this off unless you mean it.
          </p>
        )}
        <p className="help">This key: {scopeLabels[scope]}. Without either box it can only read your accounts and posts.</p>
        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
        <button className="primary" type="submit" disabled={busy}>
          {busy ? "Creating…" : "Create key"}
        </button>
      </form>

      {keys && keys.length > 0 && (
        <>
          <h3 className="keys-h">Keys</h3>
          <ul className="account-list">
            {keys.map((k) => (
              <li key={k.id}>
                <span>
                  <strong>{k.name}</strong>
                  <span className="help">
                    {scopeLabels[k.scope]} · <code>{k.display_prefix}…</code>
                  </span>
                  <span className="help">
                    {k.revoked_at
                      ? `Revoked ${day(k.revoked_at)}`
                      : k.last_used_at
                        ? `Last used ${day(k.last_used_at)}`
                        : "Not used yet"}
                  </span>
                </span>
                {!k.revoked_at && (
                  <span className="account-actions">
                    <button className="quiet danger" onClick={() => void revoke(k)}>
                      Revoke
                    </button>
                  </span>
                )}
              </li>
            ))}
          </ul>
        </>
      )}
    </dialog>
  );
}

function day(iso: string): string {
  return new Date(iso).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
}
