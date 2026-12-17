import { lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";
import { Accounts, type ConnectOutcome } from "./Accounts";
import { type Account, api, messageOf, type PlatformInfo, type Post, readToken, setUnauthorizedHandler, writeToken } from "./api";
import lockup from "./assets/lockup-horizontal-on-dark.svg";
import { Mascot3D } from "./components/Mascot3D";
import { Composer } from "./Composer";
import { type DraftLink, parseDraftLink } from "./draft-link";
import { DISCORD_URL } from "./links";
import { mcpUrl, museMessage } from "./mcp-setup";
import { ProviderSignIn } from "./ProviderSignIn";
import { platformNames } from "./rules";
import { Sent } from "./Sent";

// Its own chunk, fetched when Settings is first opened: the entry has a size budget.
const Settings = lazy(() => import("./Settings"));

// Sources live in brand/; these are copies.
function Logo() {
  return <img className="logo" src={lockup} alt="Postitheka" />;
}

export function App() {
  const [token, setToken] = useState(readToken);

  const signOut = useCallback(() => {
    writeToken(null);
    setToken(null);
  }, []);
  useEffect(() => setUnauthorizedHandler(signOut), [signOut]);

  if (!token) {
    return (
      <SignIn
        onSignIn={(t) => {
          writeToken(t);
          setToken(t);
        }}
      />
    );
  }
  return <Workspace onSignOut={signOut} />;
}

function SignIn({ onSignIn }: { onSignIn: (token: string) => void }) {
  const [value, setValue] = useState("");
  const [error, setError] = useState("");

  return (
    <main className="signin">
      <div>
        <h1 className="wordmark">
          <Logo />
        </h1>
        <p className="lede">Write once. Publish everywhere.</p>
        <ProviderSignIn onSignIn={onSignIn} />
        <form
          onSubmit={async (e) => {
            e.preventDefault();
            const token = value.trim();
            writeToken(token);
            const { error: err, response } = await api.GET("/v1/accounts");
            if (response.ok) return onSignIn(token);
            writeToken(null);
            setError(response.status === 401 ? "That token isn’t recognised. Mint a new one and paste it again." : messageOf(err));
          }}
        >
          <label htmlFor="token">API token</label>
          <input
            id="token"
            type="password"
            autoComplete="off"
            spellCheck={false}
            placeholder="pk_…"
            value={value}
            onChange={(e) => setValue(e.target.value)}
            aria-describedby="token-help"
            required
          />
          <p id="token-help" className="help">
            Mint one with <code>task user:create -- you@example.com</code> in the server’s directory.
          </p>
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <button className="primary" type="submit">
            Sign in
          </button>
        </form>
        <ConnectAssistant />
        {/* Plain links: the pages are static HTML outside the app (PRV-001). */}
        <p className="legal">
          <a href="/privacy/">Privacy</a>
          <a href="/terms/">Terms</a>
        </p>
      </div>
      <figure className="hero">
        <Mascot3D />
      </figure>
    </main>
  );
}

function Workspace({ onSignOut }: { onSignOut: () => void }) {
  const [accounts, setAccounts] = useState<Account[] | null>(null);
  const [platforms, setPlatforms] = useState<PlatformInfo[]>([]);
  const [posts, setPosts] = useState<Post[] | null>(null);
  const [loadError, setLoadError] = useState("");
  const accountsDialog = useRef<HTMLDialogElement>(null);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [outcome] = useState(readConnectOutcome);
  // A post an AI assistant prepared (MCP-001), read once from the link it gave.
  const [draft] = useState<DraftLink | null>(() => parseDraftLink(window.location.hash));

  useEffect(() => {
    if (draft) window.history.replaceState(null, "", window.location.pathname + window.location.search);
  }, [draft]);

  // Back from a platform's consent page: show how it went, then drop the
  // query so a reload does not show it again.
  useEffect(() => {
    if (!outcome) return;
    window.history.replaceState(null, "", window.location.pathname);
    accountsDialog.current?.showModal();
  }, [outcome]);

  const loadAccounts = useCallback(async () => {
    const { data, error } = await api.GET("/v1/accounts");
    if (data) setAccounts(data);
    else setLoadError(messageOf(error));
  }, []);

  const loadPosts = useCallback(async () => {
    const { data } = await api.GET("/v1/posts", { params: { query: { limit: 30 } } });
    if (data) setPosts(data);
  }, []);

  useEffect(() => {
    // oxlint-disable-next-line react/set-state-in-effect -- the first fetch; state is set after the await
    void loadAccounts();
    void loadPosts();
    void api.GET("/v1/platforms").then(({ data }) => data && setPlatforms(data));
  }, [loadAccounts, loadPosts]);

  // Poll only while something is still on its way. A finished history has
  // nothing to refresh, and an idle tab should not keep the server busy.
  // Not handing_off: that waits on a phone, which may never report back, and
  // polling for it would never stop.
  // A first comment follows its post (POST-002), so a published target can still be in flight.
  const inFlight = posts?.some((p) =>
    p.targets.some((t) => ["pending", "publishing", "posting"].some((s) => s === t.status || s === t.comment_status)),
  );
  useEffect(() => {
    if (!inFlight) return undefined;
    const id = setInterval(() => void loadPosts(), 2000);
    return () => clearInterval(id);
  }, [inFlight, loadPosts]);

  return (
    <>
      <header className="bar">
        <span className="wordmark">
          <Logo />
        </span>
        <nav>
          <button className="quiet" onClick={() => accountsDialog.current?.showModal()}>
            Accounts{accounts && accounts.length > 0 ? ` (${accounts.length})` : ""}
          </button>
          <button className="quiet" onClick={() => setSettingsOpen(true)}>
            Settings
          </button>
          <a className="quiet" href={DISCORD_URL} target="_blank" rel="noopener noreferrer">
            Join us on Discord
          </a>
          <button className="quiet" onClick={onSignOut}>
            Sign out
          </button>
        </nav>
      </header>

      {loadError && (
        <p className="error banner" role="alert">
          {loadError}
        </p>
      )}

      {draft && (
        <p className="notice banner" role="status">
          Your assistant prepared this post. Check it, attach any photos or video, then press Publish.
        </p>
      )}

      <main className="desk">
        <Composer
          initial={draft}
          accounts={accounts}
          platforms={platforms}
          onConnect={() => accountsDialog.current?.showModal()}
          onPublished={(post) => setPosts((prev) => [post, ...(prev ?? [])])}
        />
        <Sent
          posts={posts}
          accounts={accounts ?? []}
          onChanged={(post) => setPosts((prev) => prev?.map((p) => (p.id === post.id ? post : p)) ?? prev)}
          onRemoved={(id) => setPosts((prev) => prev?.filter((p) => p.id !== id) ?? prev)}
        />
      </main>

      <Accounts
        ref={accountsDialog}
        accounts={accounts ?? []}
        platforms={platforms}
        outcome={outcome}
        onChanged={loadAccounts}
      />
      {settingsOpen && (
        <Suspense fallback={null}>
          <Settings onClose={() => setSettingsOpen(false)} />
        </Suspense>
      )}
    </>
  );
}

// The redirect names no platform on failure: the server only knows the
// outcome, and the platform's own message never travels in a URL.
const connectFailed = "Not connected: the platform did not accept the sign-in. Try again.";
const connectFailures: Record<string, string> = {
  cancelled: "Not connected: access was not granted on the platform’s page.",
  expired: "Not connected: the sign-in page was open too long. Try again.",
  failed: connectFailed,
};

function readConnectOutcome(): ConnectOutcome | null {
  const q = new URLSearchParams(window.location.search);
  const connected = q.get("connected");
  if (connected) return { ok: true, text: `${platformNames[connected] ?? connected} connected.` };
  const failure = q.get("connect_error");
  if (failure) return { ok: false, text: connectFailures[failure] ?? connectFailed };
  return null;
}

/** The public side of MCP-001: how to use Postitheka from an AI assistant, on the page people
 * land on. No tool counts and no partners: the message, the generic client block, and where
 * the key comes from. */
function ConnectAssistant() {
  const url = mcpUrl(window.location.origin);
  return (
    <details className="assistant">
      <summary>Use Postitheka from your AI assistant</summary>
      <p className="help">
        Works with Muse and any MCP client. After you sign in, create a key in Settings, then send Muse this:
      </p>
      <pre className="setup-message">{museMessage(url)}</pre>
      <p className="help">
        Any other MCP client: streamable HTTP at <code>{url}</code> with the header{" "}
        <code>Authorization: Bearer &lt;key&gt;</code>. Paste your key only into your assistant’s secure credential
        prompt, never into a chat. A key reads by default; publishing is something you turn on for it.
      </p>
    </details>
  );
}
