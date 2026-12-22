import { useState } from "react";
import { api, type Brand, messageOf } from "./api";
import "./BrandDefaults.css";

/** What each brand's posts start with (BRAND-002): for now the first comment. */
export default function BrandDefaults({ brands, onChanged }: { brands: Brand[]; onChanged: () => Promise<void> }) {
  const [error, setError] = useState("");

  // Saved when the field is left, as an account's brand is.
  async function save(brand: Brand, value: string) {
    const comment = value.trim();
    if (comment === (brand.default_first_comment ?? "")) return;
    try {
      const { error: err } = await api.PATCH("/v1/brands/{brandId}", {
        params: { path: { brandId: brand.id } },
        body: { default_first_comment: comment },
      });
      setError(err ? messageOf(err) : "");
      if (!err) await onChanged();
    } catch {
      // The field keeps what was typed; leaving it again tries again.
      setError(`The first comment for ${brand.name} was not saved: the connection dropped.`);
    }
  }

  return (
    <section className="brand-defaults" aria-labelledby="brand-defaults-h">
      <h3 id="brand-defaults-h">First comment by brand</h3>
      <p className="help">Filled in when you write under the brand. You can change it before you publish.</p>
      {brands.map((b) => (
        <label key={b.id}>
          {b.name}
          <textarea
            // Remounts with what was saved, so the trimmed text is what shows.
            key={b.default_first_comment ?? ""}
            rows={2}
            maxLength={5000}
            placeholder="Hashtags and links"
            defaultValue={b.default_first_comment ?? ""}
            onBlur={(e) => void save(b, e.target.value)}
          />
        </label>
      ))}
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
    </section>
  );
}
