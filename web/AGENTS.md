# Postitheka web

<!-- ui-rules:web -->

## Web UI rules

- **Customize primitives:** Never ship default shadcn/ui, Tailwind or chart-library palettes untouched. Use this project's theme tokens and surface hierarchy.
- **Layout and responsive range:** Do NOT default to centered glowing heroes, rows of three identical feature cards, or bento grids for sequential content. Constrain the layout width so trailing status and actions stay visually paired on ultrawide screens. Verify at 320px width and at 200% zoom: no horizontal overflow, no clipped text.
- **Full state coverage:** Every data-driven view MUST handle loading, empty, error and overflow (long strings, 500+ items). Guard forms against double submit, and cancel or ignore stale responses in search and filter inputs.
- **Semantics and accessibility:** Use native `<button>`, `<a>` and form controls (directly or through this repo's components), never `<div onClick>`. Preserve visible focus rings, logical tab order and accessible names on icon-only controls. Targets are at least 24×24 CSS px; prefer 44px on primary actions.
- **Task-first navigation:** Group navigation by user tasks, not database tables. Do not put a sign-up wall before the first value unless the product requires it.

<!-- /ui-rules:web -->
