import { ALL_BRANDS, type BrandFilter } from "./brands";

interface Props {
  label: string;
  names: string[];
  shown: BrandFilter;
  onShow: (next: BrandFilter) => void;
}

/** All, then each brand: which ones are on screen. Nothing until there is a brand. */
export function BrandChips({ label, names, shown, onShow }: Props) {
  if (names.length === 0) return null;
  return (
    <div className="brands" role="group" aria-label={label}>
      <button type="button" aria-pressed={shown.kind === "all"} onClick={() => onShow(ALL_BRANDS)}>
        All
      </button>
      {names.map((b) => (
        <button
          key={b}
          type="button"
          aria-pressed={shown.kind === "brand" && shown.brand === b}
          onClick={() => onShow({ kind: "brand", brand: b })}
        >
          {b}
        </button>
      ))}
    </div>
  );
}
