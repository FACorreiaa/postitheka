import { lazy, type Ref, Suspense, useState } from "react";
import { type Account, api, type Brand, messageOf, type PlatformInfo } from "./api";
import { brandsOf } from "./brands";
import { ConnectOptions, useOAuthConnect } from "./Connect";
import { DeleteAccount } from "./DeleteAccount";
import { platformNames } from "./rules";

// Its own chunk: only someone who uses brands needs it, and the entry has a size budget.
const BrandDefaults = lazy(() => import("./BrandDefaults"));

/** What came back from a platform's consent page, read from the URL. */
export interface ConnectOutcome {
  ok: boolean;
  text: string;
}

interface Props {
  ref: Ref<HTMLDialogElement>;
  accounts: Account[];
  brands: Brand[];
  platforms: PlatformInfo[];
  outcome: ConnectOutcome | null;
  onChanged: () => Promise<void>;
  onDeleted: () => void;
}

export function Accounts({ ref, accounts, brands, platforms, outcome, onChanged, onDeleted }: Props) {
  const [error, setError] = useState("");
  // Reconnect leaves for the platform's page, as connecting does.
  const reconnect = useOAuthConnect();
  const oauth = platforms.filter((p) => p.connect === "oauth");

  // Saved when the field is left, like a rename: there is no Save button to
  // forget. An unchanged value sends nothing.
  async function setBrand(account: Account, value: string) {
    const brand = value.trim();
    if (brand === (account.brand ?? "")) return;
    const { error: err } = await api.PATCH("/v1/accounts/{accountId}", {
      params: { path: { accountId: account.id } },
      body: { brand },
    });
    setError(err ? messageOf(err) : "");
    await onChanged();
  }

  async function disconnect(id: string) {
    const { error: err } = await api.DELETE("/v1/accounts/{accountId}", {
      params: { path: { accountId: id } },
    });
    if (err) setError(messageOf(err));
    await onChanged();
  }

  return (
    <dialog ref={ref} className="accounts" aria-labelledby="accounts-h">
      <header>
        <h2 id="accounts-h">Accounts</h2>
        <form method="dialog">
          <button className="quiet" aria-label="Close">
            Done
          </button>
        </form>
      </header>

      {accounts.length > 0 && (
        <ul className="account-list">
          {accounts.map((a) => (
            <li key={a.id}>
              <span>
                <strong>{a.display_name}</strong>
                <span className="help">{platformNames[a.platform] ?? a.platform}</span>
                {a.needs_reconnect && (
                  <span className="stale-note">
                    {a.platform === "discord"
                      ? "The webhook no longer works. Connect the channel again below, then disconnect this one."
                      : "Access expired or was withdrawn. Reconnect to post here again."}
                  </span>
                )}
              </span>
              <span className="account-actions">
                <input
                  // Remounts with the saved value, so a refused edit snaps back.
                  key={a.brand ?? ""}
                  className="brand-input"
                  aria-label={`Brand for ${a.display_name}`}
                  placeholder="Brand"
                  list="brand-options"
                  maxLength={40}
                  defaultValue={a.brand ?? ""}
                  onBlur={(e) => void setBrand(a, e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") e.currentTarget.blur();
                  }}
                />
                {a.needs_reconnect && oauth.some((p) => p.platform === a.platform) && (
                  <button
                    className="secondary"
                    disabled={reconnect.leaving !== ""}
                    onClick={() => void reconnect.start(a.platform)}
                  >
                    {reconnect.leaving === a.platform ? "Opening…" : "Reconnect"}
                  </button>
                )}
                <button className="quiet danger" onClick={() => void disconnect(a.id)}>
                  Disconnect
                </button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <datalist id="brand-options">
        {brandsOf(accounts).map((b) => (
          <option key={b} value={b} />
        ))}
      </datalist>
      {accounts.length > 0 && (
        <p className="help">A brand groups the accounts of one product, so the composer can show them alone.</p>
      )}
      {brands.length > 0 && (
        <Suspense fallback={null}>
          <BrandDefaults brands={brands} onChanged={onChanged} />
        </Suspense>
      )}

      {outcome && (
        <p className={outcome.ok ? "notice" : "error"} role="status">
          {outcome.text}
        </p>
      )}

      {(error || reconnect.error) && (
        <p className="error" role="alert">
          {error || reconnect.error}
        </p>
      )}

      <ConnectOptions platforms={platforms} onConnected={onChanged} />

      <DeleteAccount onDeleted={onDeleted} />
    </dialog>
  );
}
