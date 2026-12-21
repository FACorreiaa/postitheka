// The first run (ONB-001): someone signed in with no connected account sees where a post can go
// before an empty composer. Whether it applies comes from the accounts list, which is the
// server's truth; the only thing kept on this device is that the person chose to skip it.

/**
 * Whether this session started with no accounts. null until the list first arrives, so a slow or
 * failed load never shows the first run to someone who has accounts. Any account ends it for the
 * session: disconnecting the last one later lands in the composer, not back here.
 */
export type Eligibility = boolean | null;

export function nextEligibility(prev: Eligibility, accounts: readonly unknown[] | null): Eligibility {
  if (accounts === null) return prev;
  if (accounts.length > 0) return false;
  return prev ?? true;
}

export function showsFirstRun(eligible: Eligibility, accounts: readonly unknown[] | null, skipped: boolean): boolean {
  return eligible === true && accounts !== null && accounts.length === 0 && !skipped;
}

/**
 * The first accounts list is still on its way and could still lead to the first run: show a
 * neutral wait, not the desk the first run would replace a moment later. Never after a skip (the
 * desk comes either way) or once the load has failed (the desk, as before the first run existed).
 */
export function awaitsFirstList(eligible: Eligibility, skipped: boolean, loadFailed: boolean): boolean {
  return eligible === null && !skipped && !loadFailed;
}

const SKIPPED_KEY = "postitheka.firstRun.skipped";

type FlagStore = Pick<Storage, "getItem" | "setItem" | "removeItem">;

export function readSkipped(store: FlagStore = localStorage): boolean {
  try {
    return store.getItem(SKIPPED_KEY) === "1";
  } catch {
    return false;
  }
}

/** false clears it: on sign-out, so the next person on this device is not skipped past it. */
export function writeSkipped(skipped: boolean, store: FlagStore = localStorage) {
  try {
    if (skipped) store.setItem(SKIPPED_KEY, "1");
    else store.removeItem(SKIPPED_KEY);
  } catch {
    // Private mode without storage: the choice lasts for this page only.
  }
}
