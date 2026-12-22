import { useState } from "react";
import { deleteUser } from "./delete-user";

/** Deletes the person's own Postitheka account (AUTH-003), last in the Accounts dialog. "Account"
 * means a destination everywhere else in this dialog, so the heading says which one this is.
 * Asked twice, since nothing brings it back. */
export function DeleteAccount({ onDeleted }: { onDeleted: () => void }) {
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function confirm() {
    setBusy(true);
    setError("");
    const message = await deleteUser();
    setBusy(false);
    if (message) setError(message);
    else onDeleted();
  }

  return (
    <section className="connect own-account" aria-labelledby="own-account-h">
      <h3 id="own-account-h">Your Postitheka account</h3>
      {asking ? (
        <>
          <p className="help">
            This deletes your Postitheka account, its connected accounts, every post and file in it, and any assistant
            keys. Scheduled posts will not go out. Posts already published stay on their platforms. It cannot be undone.
          </p>
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <div className="connect-buttons">
            <button type="button" className="secondary destructive" disabled={busy} onClick={() => void confirm()}>
              {busy ? "Deleting…" : "Delete everything"}
            </button>
            {/* Focused on the way in: the button just pressed is gone, and on a phone this row opens
                below the fold, which focus scrolls to. */}
            <button type="button" className="quiet" autoFocus disabled={busy} onClick={() => setAsking(false)}>
              Keep my account
            </button>
          </div>
        </>
      ) : (
        <button type="button" className="quiet danger" onClick={() => setAsking(true)}>
          Delete account
        </button>
      )}
    </section>
  );
}
