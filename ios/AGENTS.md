# Postitheka for iPhone

<!-- ui-rules:ios -->

## iOS UI rules

- **Native navigation:** Use a tab bar (3–5 destinations) and `NavigationStack`. NEVER put a web-style top-left logo on every screen, hide primary routes in a hamburger menu, or show tutorial tooltips on first tap.
- **Platform fidelity:** Use bottom sheets for mid-flow choices, not top-anchored web modals. Never swallow or block the swipe-back gesture.
- **Safe areas and gestures:** Respect the status bar, notch and home indicator insets on every scroll container and sticky bar. Inset horizontal carousels and sliders, or yield at the edges, so they do not hijack swipe-back.
- **Ergonomics and targets:** Minimum hit region **44×44 pt**; the drawn icon may be smaller. Keep primary actions in the lower thumb zone. Never put a destructive action where the thumb rests, or a primary action in an unreachable top corner.
- **Dynamic Type:** Use Dynamic Type styles, never fixed heights that clip text at 200% size. Use lazy containers for long lists, not `ForEach` in a plain stack over unbounded arrays. Verify the keyboard never covers the focused input or the submit button.
- **Glass restraint:** Liquid Glass ONLY on the topmost navigation and control layers (tab bars, toolbars, sheets), never on content cards and never glass over glass. Wrap grouped custom glass controls in `GlassEffectContainer`.
- **True dark mode:** Do NOT invert the light palette. Use stepped dark gray surfaces, not pure `#000` everywhere, and lower accent saturation.
- **Offline states:** Never answer a dropped connection with a generic "Something went wrong". Show an offline indicator, keep cached content, and offer an explicit retry.
- **Single framework era:** Match the repo's API generation. NEVER mix `NavigationView` with `NavigationStack`, or `ObservableObject` with `@Observable`.

<!-- /ui-rules:ios -->
