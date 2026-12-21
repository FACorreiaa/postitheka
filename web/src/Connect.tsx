import { useId, useState } from "react";
import { api, messageOf, type PlatformInfo } from "./api";
import { platformNames } from "./rules";

/** Leaving for a platform's consent page. The server sends the user back to /?connected=… when
 * it is done, so success never returns here; only a refusal to start does. */
export function useOAuthConnect() {
  const [leaving, setLeaving] = useState("");
  const [error, setError] = useState("");

  async function start(platform: PlatformInfo["platform"]) {
    setLeaving(platform);
    setError("");
    const { data, error: err } = await api.POST("/v1/accounts/{platform}/connect", {
      params: { path: { platform } },
      body: { client: "web" },
    });
    if (!data) {
      setLeaving("");
      setError(messageOf(err));
      return;
    }
    window.location.assign(data.authorize_url);
  }

  return { leaving, error, start };
}

interface Props {
  platforms: PlatformInfo[];
  /** A Discord channel was connected; the caller reloads the accounts. */
  onConnected: () => Promise<void>;
}

/** Every way to connect a destination: the OAuth platforms the server offers, then a Discord
 * webhook. Accounts and the first run (ONB-001) show the same thing. */
export function ConnectOptions({ platforms, onConnected }: Props) {
  const oauth = useOAuthConnect();
  // Accounts stays mounted while the first run shows, so two of these can be in the page.
  const id = useId();
  const [url, setUrl] = useState("");
  const [name, setName] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const offered = platforms.filter((p) => p.connect === "oauth");

  async function connect(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    const { error: err } = await api.POST("/v1/accounts/discord", {
      body: { webhook_url: url.trim(), display_name: name.trim() || undefined },
    });
    setBusy(false);
    if (err) {
      setError(messageOf(err));
      return;
    }
    setUrl("");
    setName("");
    await onConnected();
  }

  return (
    <>
      {offered.length > 0 && (
        <section className="connect">
          <h3>Connect an account</h3>
          <p className="help">You sign in on the platform’s own page; Postitheka never sees your password.</p>
          <div className="connect-buttons">
            {offered.map((p) => (
              <button
                key={p.platform}
                type="button"
                className="secondary"
                disabled={oauth.leaving !== ""}
                onClick={() => void oauth.start(p.platform)}
              >
                {oauth.leaving === p.platform ? "Opening…" : `Connect ${platformNames[p.platform] ?? p.platform}`}
              </button>
            ))}
          </div>
          {oauth.error && (
            <p className="error" role="alert">
              {oauth.error}
            </p>
          )}
        </section>
      )}

      <form className="connect" onSubmit={connect}>
        <h3>Connect a Discord channel</h3>
        <p className="help">
          In Discord, open the channel’s settings, then Integrations, Webhooks, New Webhook, and Copy Webhook URL.
        </p>
        <label htmlFor={`${id}-url`}>Webhook URL</label>
        <input
          id={`${id}-url`}
          type="url"
          required
          placeholder="https://discord.com/api/webhooks/…"
          value={url}
          onChange={(e) => setUrl(e.target.value)}
        />
        <label htmlFor={`${id}-name`}>Name it (optional)</label>
        <input
          id={`${id}-name`}
          placeholder="Uses the webhook’s name if blank"
          value={name}
          onChange={(e) => setName(e.target.value)}
        />
        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
        <button className="primary" type="submit" disabled={busy}>
          {busy ? "Connecting…" : "Connect"}
        </button>
      </form>
    </>
  );
}
