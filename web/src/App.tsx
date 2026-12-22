import { lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";
import { Accounts, type ConnectOutcome } from "./Accounts";
import { type Account, api, type Brand, messageOf, type PlatformInfo, type Post, readToken, setUnauthorizedHandler, writeToken } from "./api";
import lockup from "./assets/lockup-horizontal-on-dark.svg";
import { ALL_BRANDS, type BrandFilter, filedUnder } from "./brands";
import { Mascot3D } from "./components/Mascot3D";
import { Composer } from "./Composer";
import { type DraftLink, parseDraftLink } from "./draft-link";
import { awaitsFirstList, type Eligibility, nextEligibility, readSkipped, showsFirstRun, writeSkipped } from "./first-run";
import { DISCORD_URL } from "./links";
import { mcpUrl, museMessage } from "./mcp-setup";
import { ProviderSignIn } from "./ProviderSignIn";
import { platformNames } from "./rules";
import { Sent } from "./Sent";

// Its own chunk, fetched when Settings is first opened: the entry has a size budget.
const Settings = lazy(() => import("./Settings"));
// The same for the first run (ONB-001): only someone with no account ever sees it.
const FirstRun = lazy(() => import("./FirstRun"));

// Sources live in brand/; these are copies.
function Logo() {
  return <img className="logo" src={lockup} alt="Postitheka" />;
}

export function App() {
  const [token, setToken] = useState(readToken);
  // Said once, on the sign-in page the person lands on after deleting their account (AUTH-003).
  const [deleted, setDeleted] = useState(false);

  const signOut = useCallback(() => {
    writeToken(null);
    writeSkipped(false);
    setToken(null);
  }, []);
  useEffect(() => setUnauthorizedHandler(signOut), [signOut]);

  if (!token) {
    return (
      <SignIn
        deleted={deleted}
        onSignIn={(t) => {
          setDeleted(false);
          writeToken(t);
          setToken(t);
        }}
      />
    );
  }
  return (
    <Workspace
      onSignOut={signOut}
      onDeleted={() => {
        setDeleted(true);
        signOut();
      }}
    />
  );
}

function SignIn({ deleted, onSignIn }: { deleted: boolean; onSignIn: (token: string) => void }) {
  const [value, setValue] = useState("");
  const [error, setError] = useState("");

  return (
    <main className="signin">
      <div>
        <h1 className="wordmark">
          <Logo />
        </h1>
        <p className="lede">Write once. Publish everywhere.</p>
        {deleted && (
          <p className="notice" role="status">
            Your account and everything in it is deleted.
          </p>
        )}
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

function Workspace({ onSignOut, onDeleted }: { onSignOut: () => void; onDeleted: () => void }) {
  const [accounts, setAccounts] = useState<Account[] | null>(null);
  const [platforms, setPlatforms] = useState<PlatformInfo[]>([]);
  const [posts, setPosts] = useState<Post[] | null>(null);
  const [brands, setBrands] = useState<Brand[]>([]);
  // Which brand's posts Sent holds (BRAND-002). The server filters, so a brand posted to rarely
  // still shows its posts. The ref tells an answer for the last choice from one for this.
  const [sentBrand, setSentBrand] = useState<BrandFilter>(ALL_BRANDS);
  const wanted = useRef<BrandFilter>(ALL_BRANDS);
  const [loadError, setLoadError] = useState("");
  // ONB-001: the first run, derived from the accounts list; only "skipped" is kept on the device.
  const [eligible, setEligible] = useState<Eligibility>(null);
  const [skipped, setSkipped] = useState(readSkipped);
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
    if (data) {
      setAccounts(data);
      setEligible((prev) => nextEligibility(prev, data));
    } else setLoadError(messageOf(error));
  }, []);

  const loadPosts = useCallback(async () => {
    const filter = wanted.current;
    const brand = filter.kind === "brand" ? filter.brand : undefined;
    const { data } = await api.GET("/v1/posts", { params: { query: { limit: 30, brand } } });
    if (data && wanted.current === filter) setPosts(data);
  }, []);

  const showSent = useCallback(
    (next: BrandFilter) => {
      wanted.current = next;
      setSentBrand(next);
      setPosts(null);
      void loadPosts();
    },
    [loadPosts],
  );

  const loadBrands = useCallback(async () => {
    const { data } = await api.GET("/v1/brands");
    if (!data) return;
    setBrands(data);
    // The chosen brand can go with the last account and post that carried it.
    const filter = wanted.current;
    if (filter.kind === "brand" && !data.some((b) => b.name === filter.brand)) showSent(ALL_BRANDS);
  }, [showSent]);

  // A brand is made by naming it on an account, so the two are read together.
  const accountsChanged = useCallback(async () => {
    await Promise.all([loadAccounts(), loadBrands()]);
  }, [loadAccounts, loadBrands]);

  useEffect(() => {
    // oxlint-disable-next-line react/set-state-in-effect -- the first fetch; state is set after the await
    void accountsChanged();
    void loadPosts();
    void api.GET("/v1/platforms").then(({ data }) => data && setPlatforms(data));
  }, [accountsChanged, loadPosts]);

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

  const firstRun = showsFirstRun(eligible, accounts, skipped);
  // Neither the desk nor the first run until the first accounts list decides between them. Only
  // the accounts load sets loadError; a failure there falls back to the desk.
  const waiting = awaitsFirstList(eligible, skipped, loadError !== "");
  const wait = (
    <p className="help waiting" role="status">
      Loading…
    </p>
  );
  const skipFirstRun = (value: boolean) => {
    writeSkipped(value);
    setSkipped(value);
  };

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
          {/* The Settings dialog, named for what it is for so people find it (MCP-001). Short on a
              phone, where the four links share one row. */}
          <button className="quiet" onClick={() => setSettingsOpen(true)}>
            <span className="long">Connect your </span>AI assistant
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

      {waiting && wait}

      {firstRun && (
        <Suspense fallback={wait}>
          <FirstRun platforms={platforms} onConnected={loadAccounts} onSkip={() => skipFirstRun(true)} />
        </Suspense>
      )}

      {draft && !firstRun && !waiting && (
        <p className="notice banner" role="status">
          Your assistant prepared this post. Check it, attach any photos or video, then press Publish.
        </p>
      )}

      {/* Hidden, not unmounted, under the first run: "Choose a destination" must not lose a post
          already being written. */}
      <main className="desk" hidden={firstRun || waiting}>
        <Composer
          initial={draft}
          accounts={accounts}
          brands={brands}
          platforms={platforms}
          onConnect={() => accountsDialog.current?.showModal()}
          onFirstRun={() => {
            setEligible(true);
            skipFirstRun(false);
          }}
          onPublished={(post) => {
            // Never hidden from the person who just sent it.
            if (filedUnder(post, sentBrand)) setPosts((prev) => [post, ...(prev ?? [])]);
            else showSent(ALL_BRANDS);
          }}
        />
        <Sent
          posts={posts}
          accounts={accounts ?? []}
          brands={brands.map((b) => b.name)}
          shown={sentBrand}
          onShow={showSent}
          onChanged={(post) => setPosts((prev) => prev?.map((p) => (p.id === post.id ? post : p)) ?? prev)}
          onRemoved={(id) => setPosts((prev) => prev?.filter((p) => p.id !== id) ?? prev)}
        />
      </main>

      <Accounts
        ref={accountsDialog}
        accounts={accounts ?? []}
        brands={brands}
        platforms={platforms}
        outcome={outcome}
        onChanged={accountsChanged}
        onDeleted={onDeleted}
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

/** The public side of MCP-001, on the page people land on: the message and the generic client
 * block. No tool counts and no partners. */
function ConnectAssistant() {
  const url = mcpUrl(window.location.origin);
  return (
    <details className="assistant">
      <summary>Use Postitheka from your AI assistant</summary>
      <p className="help">Works with Muse and any MCP client. Sign in, create a key in Settings, then send Muse this:</p>
      <pre className="setup-message">{museMessage(url)}</pre>
      <p className="help">
        Other clients: <code>{url}</code> with <code>Authorization: Bearer &lt;key&gt;</code>. Enter the key only in your
        assistant’s secure credential prompt.
      </p>
    </details>
  );
}
