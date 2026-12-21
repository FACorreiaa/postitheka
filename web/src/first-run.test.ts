import { describe, expect, it } from "vitest";
import { awaitsFirstList, type Eligibility, nextEligibility, readSkipped, showsFirstRun, writeSkipped } from "./first-run";

const account = { id: "a1" };

/** The gate after a sequence of accounts lists, as the workspace sees them arrive. */
function after(...lists: (readonly unknown[] | null)[]): { eligible: Eligibility; shown: boolean } {
  let eligible: Eligibility = null;
  for (const list of lists) eligible = nextEligibility(eligible, list);
  return { eligible, shown: showsFirstRun(eligible, lists.at(-1) ?? null, false) };
}

function memoryStore() {
  const values = new Map<string, string>();
  return {
    getItem: (k: string) => values.get(k) ?? null,
    setItem: (k: string, v: string) => void values.set(k, v),
    removeItem: (k: string) => void values.delete(k),
  };
}

describe("first run", () => {
  it("is not shown before the accounts list arrives, nor when it fails to", () => {
    expect(after(null).shown).toBe(false);
    expect(after(null, null).shown).toBe(false);
  });

  it("is shown when the list arrives empty", () => {
    expect(after(null, []).shown).toBe(true);
  });

  it("is not shown to someone with an account", () => {
    expect(after([account]).shown).toBe(false);
  });

  it("gets out of the way the moment one account exists", () => {
    expect(after([], [account]).shown).toBe(false);
  });

  it("does not come back when the last account is disconnected in the same session", () => {
    expect(after([], [account], []).shown).toBe(false);
  });

  it("stays shown across a refresh that is still empty", () => {
    expect(after([], null, []).shown).toBe(true);
  });

  it("is not shown once skipped", () => {
    expect(showsFirstRun(true, [], true)).toBe(false);
  });

  it("keeps the skip on this device, and sign-out clears it", () => {
    const store = memoryStore();
    expect(readSkipped(store)).toBe(false);
    writeSkipped(true, store);
    expect(readSkipped(store)).toBe(true);
    writeSkipped(false, store);
    expect(readSkipped(store)).toBe(false);
  });

  it("treats storage that throws as not skipped", () => {
    const broken = {
      getItem: () => {
        throw new Error("denied");
      },
      setItem: () => {
        throw new Error("denied");
      },
      removeItem: () => {
        throw new Error("denied");
      },
    };
    expect(readSkipped(broken)).toBe(false);
    expect(() => writeSkipped(true, broken)).not.toThrow();
  });
});

describe("waiting for the first accounts list", () => {
  it("waits, showing neither the desk nor the first run, until the list arrives", () => {
    expect(awaitsFirstList(after(null).eligible, false, false)).toBe(true);
    expect(awaitsFirstList(after(null, []).eligible, false, false)).toBe(false);
    expect(awaitsFirstList(after([account]).eligible, false, false)).toBe(false);
  });

  it("falls back to the desk when the first load fails", () => {
    expect(awaitsFirstList(null, false, true)).toBe(false);
    expect(showsFirstRun(null, null, false)).toBe(false);
  });

  it("does not wait after a skip: the desk comes either way", () => {
    expect(awaitsFirstList(null, true, false)).toBe(false);
  });

  it("ignores a failure once a list has arrived", () => {
    expect(awaitsFirstList(after([]).eligible, false, true)).toBe(false);
    expect(showsFirstRun(after([]).eligible, [], false)).toBe(true);
  });
});
