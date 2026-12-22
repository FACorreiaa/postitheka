import { describe, expect, it } from "vitest";
import type { Account } from "./api";
import { ALL_BRANDS, brandsOf, commentUnder, filedUnder, matchesBrand, resolveFilter } from "./brands";

function account(id: string, brand?: string): Account {
  return {
    id,
    platform: "discord",
    display_name: id,
    created_at: "2026-11-14T00:00:00Z",
    brand,
  };
}

const accounts = [account("1", "norviq"), account("2", "Aaru"), account("3"), account("4", "Aaru")];

describe("brands", () => {
  it("lists each brand once, alphabetically whatever its case", () => {
    expect(brandsOf(accounts)).toEqual(["Aaru", "norviq"]);
    expect(brandsOf([account("1")])).toEqual([]);
  });

  it("shows every account under All, and only its own under a brand", () => {
    expect(accounts.filter((a) => matchesBrand(a, ALL_BRANDS)).map((a) => a.id)).toEqual(["1", "2", "3", "4"]);
    expect(accounts.filter((a) => matchesBrand(a, { kind: "brand", brand: "Aaru" })).map((a) => a.id)).toEqual([
      "2",
      "4",
    ]);
  });

  it("falls back to All when the chosen brand is gone", () => {
    expect(resolveFilter(accounts, { kind: "brand", brand: "Loci" })).toEqual(ALL_BRANDS);
    expect(resolveFilter(accounts, { kind: "brand", brand: "Aaru" })).toEqual({
      kind: "brand",
      brand: "Aaru",
    });
  });
});

describe("a brand's default first comment (BRAND-002)", () => {
  const khepri = { kind: "brand", brand: "Khepri" } as const;
  const list = [
    { id: "1", name: "Khepri", default_first_comment: "#khepri" },
    { id: "2", name: "Norviq" },
  ];

  it("fills in while the person has written none", () => {
    expect(commentUnder(null, khepri, list)).toBe("#khepri");
  });

  it("never replaces what was written, or a comment cleared on purpose", () => {
    expect(commentUnder("#mine", khepri, list)).toBe("#mine");
    expect(commentUnder("", khepri, list)).toBe("");
  });

  it("is empty for a brand without one, under All, and before the brands load", () => {
    expect(commentUnder(null, { kind: "brand", brand: "Norviq" }, list)).toBe("");
    expect(commentUnder(null, ALL_BRANDS, list)).toBe("");
    expect(commentUnder(null, khepri, [])).toBe("");
  });
});

describe("filedUnder", () => {
  it("shows every post under All, and only the brand's own under a brand", () => {
    expect(filedUnder({}, ALL_BRANDS)).toBe(true);
    expect(filedUnder({ brand: "Khepri" }, ALL_BRANDS)).toBe(true);
    expect(filedUnder({ brand: "Khepri" }, { kind: "brand", brand: "Khepri" })).toBe(true);
    expect(filedUnder({ brand: "khepri" }, { kind: "brand", brand: "Khepri" })).toBe(false);
    expect(filedUnder({}, { kind: "brand", brand: "Khepri" })).toBe(false);
  });
});
