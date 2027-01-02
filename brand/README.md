# Brand assets

Cut from the key art in `source/postitheka-key-art.png`, which the owner chose on 2026-11-05 to
replace the earlier blue set: stamp logo, postman mascot, gold on night. The apps follow it, and
the owner keeps the visual verdict.

## What to use where

| Need | File |
| --- | --- |
| Web header, docs, README | `svg/lockup-horizontal-on-dark.svg`; `-on-light` for a white page such as a README |
| Splash, About, marketing | `svg/lockup-stacked-on-{light,dark}.svg`, `mascot/mascot.png` |
| Mark alone (nav, loaders) | `svg/mark-on-{light,dark}.svg`; `svg/mark-mono.svg` takes `currentColor` |
| Wordmark alone | `svg/wordmark-on-{light,dark}.svg`, `svg/wordmark-mono.svg` |
| Browser tab | `icons/favicon.ico` (16, 32, 48) and `icons/favicon-32.png` |
| PWA manifest, link preview | `icons/icon-{192,512}.png` (`any`, transparent outside the tile; 512 is the `og:image`), `icons/icon-maskable-{192,512}.png` (`maskable`) |
| iOS home screen (web) | `icons/apple-touch-icon.png` (180, no alpha) |
| iOS app icon | `icons/ios-appicon-1024.png` (no alpha, square: iOS applies the mask) |
| iOS sign-in lockup | `Lockup.imageset`: `svg/lockup-stacked-on-dark.svg` rendered to PNG at 3x, since the catalog's SVG support is not trusted with this mark's masks |
| Android adaptive icon | `icons/android-adaptive-foreground.png` (432 px) on background `#0B0E14` |
| Mascot in UI (empty states, onboarding) | `mascot/mascot-{256,512}.{png,webp}`, transparent |
| Mascot as avatar | `mascot/mascot-avatar{,-256}.png`, circular |

**App and browser icons** (owner, 2026-11-16) come from the emblem in
`source/postitheka-app-icon-emblem.png`: the P in a postman's cap, on the night tile. They replace
the stamp icons in the tab, the PWA, the home screen and the iOS app icon; the stamp mark,
wordmark and mascot stay everywhere else. `tools/build_app_icon.py` cuts them: full bleed past the
rim where the platform applies its own mask (iOS, apple-touch-icon, maskable), the tile with a
transparent outside where the picture is shown as is. At 16 px the emblem is a P on a tile and
little more. `svg/favicon.svg`, the stamp and one postcard, is kept but no longer served. The mark is rebuilt as geometry measured from the art rather than traced, so it stays
crisp at every size. The wordmark is a potrace trace of the key art's lettering.

The mascot is a cutout of a 1672 px render, so `mascot.png` (718x646) is the largest it gets without
upscaling. The holographic cards it hands out in the art are left out.

## Colours

The apps are dark only, because the art is. `web/src/styles.css` and the iOS asset catalog hold the
same values.

| Token | Value | For |
| --- | --- | --- |
| Night | `#0B0E14` | The page |
| Sheet | `#151923` | Cards, fields, a stamp's window |
| Stamp | `#2A2F3C` | An unchosen stamp's perforated frame. Too faint at 1.44:1; it needs 3:1 on Night and on Sheet (UIX-002) |
| Cream | `#F3E3CB` | Text, the wordmark |
| Muted | `#A89D8E` | Secondary text on the web; iOS uses the system's |
| Gold | `#E0AE6E` | Actions, a chosen stamp; the iOS accent colour |
| Gold bright | `#F4CC94` | Hover, focus |
| On gold | `#17120B` | Text on a gold button |
| Glow | `#7FE3F2` | One meaning: on its way or landed. The postmark, "Sending" |
| Cancel | `#F0837A` | "Not sent", errors. Not in the art: a failure must not read as brand |

## Mark gradients

| Part | Value |
| --- | --- |
| Stamp, arc | `#F4CC94` to `#B27A3C` |
| Front card | `#FBF0DE` to `#E2C9A6` |
| Icon tile | `#1A1E29` to `#0B0E14` |

## Rebuilding

Needs `rsvg-convert` and Python with Pillow and numpy; the mascot cutout also used `rembg`
(BiRefNet-general model) and is kept as `source/mascot-cutout-raw.png`, so it need not rerun.

```sh
# From brand/. Only if the art changes: the lettering is thresholded from a 6x upscale
# of (100,497)-(722,604) in the key art, and the result is committed.
python tools/build_mark.py svg
rsvg-convert -w 3732 -h 642 tools/wordmark-trace.svg -o /tmp/word.png
python tools/build_word.py tools/wordmark-trace.svg /tmp/word.png svg
python tools/build_raster.py source/mascot-cutout-raw.png .
```

The app and browser icons, from the emblem:

```sh
# From the repo root.
uv run --with pillow python3 brand/tools/build_app_icon.py brand/source/postitheka-app-icon-emblem.png brand
cp brand/icons/{favicon.ico,favicon-32.png,apple-touch-icon.png,icon-192.png,icon-512.png,icon-maskable-192.png,icon-maskable-512.png} web/public/
cp brand/icons/ios-appicon-1024.png ios/Postitheka/Assets.xcassets/AppIcon.appiconset/AppIcon.png
```

## 3D mascot (beta only, BRD-001)

An experiment the owner judges on a device before anything reaches production. It is the one
exception to "the mascot is the postman": the owner supplied a 3D kit of a different robot
(white and blue, holding a tablet with a P-arrow mark) and decided on 2026-11-13 to try it
**recoloured to this palette, on beta only**. It is not the approved mascot, and it does not
replace any file above.

- **Never in production.** The web shows it only when `MASCOT_3D_MODEL_URL` is set, and only a
  beta or local environment sets it. The iOS app compiles it into Debug and Beta builds only;
  `Release.xcconfig` excludes the view, the model and the motion file, and
  `ios/tools/release-proof.sh` fails if a Release build contains any of them.
- **The tablet is back, by the owner's choice on 2026-11-15** (source `Postitheka_Mascot_iOS.glb`).
  It was removed on 2026-11-13 because the mark on it is the kit's P-arrow, not the stamp, and
  a recolour cannot change a shape. That is still true: the mark is on the tablet, in cyan.
  Whether it stays is the owner's call on the device check.
- **A smile is drawn on the visor,** under the eyes. The kit's model has eyes only; the build
  script makes the mouth (`smile`, sized from the visor by the `SMILE` table) and lights it
  like the eyes. `--no-smile` builds without it.
- **Colours are tokens.** The build script paints each material with a token read from
  `web/src/styles.css`, and the scene's lights are tokens too (gold key light, glow rim). No
  hex literal in the 3D code; `scripts/brand-guard.sh` checks.
- **Motion is data:** `design/mascot-motion.json`, applied by one pure driver per client
  (`web/src/lib/mascot-motion.ts`, `PostithekaKit` `MascotMotion`). It floats on the flat
  mascot's period, sways slightly, rises in once, and on the web turns a little toward the
  pointer. No eyes move: the model has no rig.
- **The flat mascot is the first paint and the fallback.** It stays under reduced motion,
  Save-Data, Low Power Mode, without WebGL, or when the model does not load.

Rebuild, from the repo root, after any change to the paint or the source:

```sh
python3 -I brand/tools/build_mascot3d.py \
    --src ~/Work/production/apps/postitheka-3d-src-tablet/Postitheka_Mascot_iOS.glb \
    --out out/mascot3d --ios ios/Postitheka/Mascot3D
```

Locally, set `MASCOT_3D_MODEL_URL=/mascot3d/mascot.glb` in `.env` and run `task dev` with
`task web:dev`; Vite serves `out/mascot3d/`. A Debug or Beta iOS build picks up the copied
`Mascot.usdz`.

The source kit stays outside the repo and is treated as untrusted: only its
`Postitheka_Mascot_iOS.glb` is copied, into an empty directory of its own, and none of its
scripts or its USDZ are used. The earlier source, `Postitheka_Mascot_Web_NoTablet.glb` in
`postitheka-3d-src/`, still builds with the same script and gives the robot without the tablet. The build output (`out/mascot3d/`, and the copy in
`ios/Postitheka/Mascot3D/`) is git-ignored.
