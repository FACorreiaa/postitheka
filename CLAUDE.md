# Postitheka

Postitheka is a cross-poster: write a post once, with text, photos or video, choose where it goes
(Discord, X, Instagram, Facebook, TikTok, WhatsApp), and it is published to each one, with the
outcome shown per destination. The name is post + *-theka*, a collection.

This file is the working contract for anyone, human or agent, changing the repo. Read
`ARCHITECTURE.md` before changing a boundary, and work from `BACKLOG.md` in order.

## Where it stands (2026-11-16)

- Built: the Go API, the publishers, the web composer, the iOS app (composer, Sent, accounts,
  assisted handoff). Live at https://postitheka.facorreia.com since 2026-11-16 (REL-004); the iOS
  app is on TestFlight. Sign in with Apple is built (AUTH-001, IOS-002), not yet used for real.
  **Strangers: 0.**
- Postitheka is not on the owner's active-projects list (`~/.claude/CLAUDE.md`), but on
  2026-10-23 the owner said to build it out (API, web, iOS) regardless of the strangers count,
  as with Aaru. Do not flag supply-side work here. What waits on the owner is listed in
  `BACKLOG.md` under "Waiting on the owner"; work around it, not on it.
- On 2026-11-05 the owner decided Postitheka promotes their own apps and is also a public product.
  **The platform phase starts from `docs/platform-rollout.md`**: decisions, what each platform
  needs, order of work.
- The owner's global rules apply here: no renames, rebrands or re-architectures until 10
  strangers have used the current version. Agents draft pixels; the owner keeps visual verdicts.

## Product rules

- **All or nothing at the door, independent after.** A post is checked against every chosen
  destination before anything is stored. If any would reject it, the API answers 422 with every
  issue and creates nothing. Once queued, each destination succeeds, retries or fails alone.
- **Never post twice.** Delivery is at least once, so a job that finds its target already
  `publishing` (the previous attempt died mid-request) marks it failed with "check the platform
  before posting again" instead of retrying. A duplicate on someone's timeline is worse than a
  failure they can retry by hand.
- **Official APIs only.** No scraping, no unofficial endpoints, no automating a platform's own
  app or website. A platform with no posting API (WhatsApp), or one the owner chose to post to
  by hand (Reddit, 2026-11-15: its API needs approval and its documented part takes no media),
  is an **assisted publish**: the iOS app hands the post to the platform's app through the
  share sheet and the user taps Send. Adding a third is the owner's call, not a default.
- **Platform limits come from the platform's docs, dated.** Every `Rules()` says when it was
  checked. Never guess a limit: Discord's was remembered as 10 MiB and is 20 MiB per file.
- **No secrets in the repo.** Every secret (database URL, encryption key, storage keys, a
  platform's OAuth client secret, analytics key) comes from the environment: `.env` locally
  (gitignored), sealed secrets in the cluster. `.env.example` holds only blanks and the
  docker-compose dev values. Clients hold none: the web app and the iOS app know the API's
  base URL and nothing else, so every call to a platform goes through the server. CI runs a
  secret scan over the history.
- **Credentials are sealed and never leave the server.** Stored encrypted with AES-256-GCM, bound
  to their account row, never logged, never in an API response, never in a URL.
- **Media bytes never pass through the API.** Clients upload straight to storage with a
  presigned URL; the server checks size and type against storage before a file can be used.
- **Posts never ping people by accident.** Discord posts go out with mentions disabled.
- **A user sees only their own data.** Every query is scoped by `user_id`; tests check it.

## Stack

| Layer | Choice |
| --- | --- |
| API | Go 1.27, `net/http` + chi, generated from `api/openapi.yaml` by oapi-codegen (strict server) |
| Database | PostgreSQL; schema in `migrations/` (goose, embedded); queries in `internal/db/queries.sql` (sqlc, pgx/v5) |
| Jobs | River (Postgres-backed): one job per post target, inserted in the post's own transaction |
| Media | S3 API through minio-go: Cloudflare R2 in production, RustFS locally |
| Credentials | `internal/secretbox`: AES-256-GCM, key from `TOKEN_ENCRYPTION_KEY` |
| Web | `web/`: Vite + React 19 + TypeScript 5.9, `openapi-fetch` with types generated from the spec, embedded in the Go binary |
| iOS | `ios/`: SwiftUI, iOS 18; `PostithekaKit` holds the client generated from the same spec by swift-openapi-generator |
| Deploy | Not set up. Will be the `maat` cluster through `~/Work/production/platform/infra` |

## Repo layout

```text
postitheka/
  api/openapi.yaml          # the contract; Go server and TS types are generated from it
  cmd/server/               # entrypoint: no args serves; migrate | user create EMAIL
  internal/
    config/                 # environment -> Config, fails loudly on anything missing
    database/               # pool, migrations (goose + River), testdb for tests
    db/                     # sqlc output; edit queries.sql, never the .go files
    httpapi/                # api.gen.go (generated) + server.go (wire <-> service)
    mcp/                    # POST /v1/mcp for AI assistants: agent keys, tools by scope (MCP-001)
    jobs/                   # River workers: publish one target, sweep uploads, expire handoffs
    media/                  # object storage, presigned URLs, filenames
    publisher/              # Publisher interface, Rules, Validate, error classes
      discord/              # one package per platform
      facebook/
      instagram/
      linkedin/
      threads/
      tiktok/
      x/
    secretbox/              # credential encryption
    idtoken/                # Sign in with Apple and Google: ID tokens checked against the provider's keys
    analytics/              # product events (PostHog); empty key sends nothing
    service/                # application behaviour: accounts, uploads, posts, tokens
  migrations/               # goose SQL; never edit one that has been applied
  web/                      # the composer; web/embed.go serves web/dist
  ios/                      # Postitheka app (views), PostithekaShare (share extension), Shared (colours for both)
                            # + PostithekaKit (generated client, model, tests)
  brand/                    # logo, icons, mascot; brand/README.md says which file goes where
  design/mascot-motion.json # the 3D mascot's motion (BRD-001); clients hold byte-identical copies
  scripts/                  # brand-guard.sh, size-budget.mjs (+ size-budget.json); run by `task check`
  docs/platform-research.md # what each platform allows (dated; re-check before building)
  docs/platform-rollout.md  # the plan for the platform phase: decisions, needs, order of work
  marketing/                # marketing agent instructions; rules/*.md are still empty
  CLAUDE.md  ARCHITECTURE.md  BACKLOG.md  README.md
```

## Commands

```sh
task db:up                          # Postgres :5452, RustFS :9020/:9021
task dev                            # API + workers on :8095, migrates on boot
task web:dev                        # composer on :5173, proxies /v1 to :8095
task user:create -- you@example.com # prints an API token (stand-in for sign-in)
task test                           # Go tests; DB tests skip without DATABASE_URL
task check                          # the gate: web lint + typecheck + tests (web:check), then codegen current, gofumpt, vet, size budget, brand guard, tests, build
task secrets                        # gitleaks over the history, as CI runs it
task generate                       # api:gen (Go + TS + Swift) and sqlc
task ios:check                      # the iOS gate: Swift client current, kit tests, Debug + Beta build, Release proof
task ios:release-proof              # Release build holds no 3D mascot model, motion file or view (BRD-001)
task ios:archive                    # signed Beta archive for devices, no upload (checks signing)
task ios:testflight                 # archive Beta and upload to App Store Connect (owner-approved only)
task build                          # web build, then one binary with the web app inside
```

## Coding conventions

- **Spec first.** An API change starts in `api/openapi.yaml`, then `task api:gen`, then the code
  the compiler points at. Generated files are committed; `task check` fails if they are stale.
- **SQL lives in `internal/db/queries.sql`.** Run `task sqlc`. No SQL strings in handlers or
  services; a transaction uses the generated queries through `Queries.WithTx`, as `CreatePost`
  does.
- **Handlers translate, services decide.** `internal/httpapi` maps wire types to service calls
  and service errors to status codes. Rules live in `internal/service` and `internal/publisher`.
- **Platform knowledge lives in its publisher package.** Nothing outside
  `internal/publisher/<platform>` names a platform's API, limits or quirks.
- **Classify publisher errors.** `publisher.Permanent` for anything a retry cannot fix,
  `publisher.RetryAfter` when the platform says how long to wait, anything else is retried.
- **Migrations are append-only.** Fix a schema mistake with a new migration, never by editing one
  that has run anywhere, including a developer's machine.
- **Tests use real Postgres** (`testdb.New`, one database per test) and **stub every platform**
  with `httptest` plus a redirecting transport. Never a real token, webhook or API key in a test.
- **Comments say why**, not what: the constraint, the trap, the alternative ruled out. Match the
  density already in the file.
- Go is formatted with gofumpt. Configuration comes from the environment through
  `internal/config`; nothing reads `os.Getenv` elsewhere.
- **Design follows the key art** (`brand/source/postitheka-key-art.png`, chosen 2026-11-05): gold on
  night, dark only on web and iOS; `brand/README.md` lists the palette and what each colour means.
- **Web:** no CSS framework. Tokens on `:root` in `web/src/styles.css`. API calls
  go through `web/src/api.ts`; client-side checks mirror `publisher.Validate` and never replace it.

<!-- ui-rules:shared -->

## UI/UX rules

These rules override default template patterns and win over this repo's `DESIGN.md`, except where a rule allows the repo's own choice. Prefer calm, restrained, utility-first interfaces over decorative chrome.

- **Tokens only:** Use semantic design tokens for color, spacing and type. NEVER hardcode hex values, arbitrary paddings or unapproved font weights in components.
- **No starter-kit look:** Do NOT default to purple-pink/blue gradients, Inter/Roboto/Manrope/DM Sans unless configured by this repo, or one corner radius on every element. Define distinct surface, border and interactive radii.
- **Stop boxing everything:** NEVER nest bordered boxes inside bordered cards. Use whitespace, typography and hairline dividers first. Keep thick single-sided colored borders for real alerts and callouts.
- **Cut badge and icon noise:** No decorative tinted pills, static "LIVE" dots, or "NEW"/"BETA"/"AI" chips on headings. No icons in translucent tinted squares on every row or card. No emojis in headings, nav labels or buttons.
- **Typography discipline:** Use sentence case for headings, buttons and tabs. NEVER add tiny all-caps eyebrow labels above headings, monospace fonts on non-developer labels, or bold sans headlines with one italic serif accent word.
- **Tight, specific copy:** Use concrete verbs on buttons ("Save invoice", "Delete account"), never "Submit" or "Continue". No subtitles under obvious nav items, no paragraphs explaining self-evident charts or tables, no strings of `·` separators.
- **No gratuitous gamification:** No confetti, streak shaming, points or celebratory banners unless explicitly requested.
- **Contrast:** At least 4.5:1 for normal text and 3:1 for large text, icons and control borders, in every theme the app has.

Before finishing UI work:

- Confirm no new hardcoded colors, arbitrary spacing or mixed-era APIs.
- Confirm empty, loading, error, offline (mobile) and long-text states exist.
- Confirm icon-only controls have accessibility labels and targets meet the platform minimum.
- Report which states and breakpoints you could not verify visually.

<!-- /ui-rules:shared -->

## Domain language

| Term | Meaning |
| --- | --- |
| **Post** | What the user wrote: text, ordered media, a time to publish. Owned by one user. |
| **Account** | A connected destination: one Discord webhook, one LinkedIn member, one Facebook Page. Holds sealed credentials; OAuth accounts carry the platform's id (`remote_id`), and reconnecting renews the same account. |
| **Target** | One post going to one account. Has its own status: `pending`, `publishing`, `published`, `failed`, or `drafted` when the platform holds it for its author to finish (TikTok); an assisted target goes `handing_off` → `handed_off` or `failed`. |
| **Publisher** | The code that knows one platform: its `Rules`, how to connect, how to publish. |
| **Rules** | A platform's limits: text length, media count, size and types. |
| **First comment** | Text posted under the post once it is out, from the same account: hashtags and links (POST-002). One per post; each target whose platform takes one has its own `comment_status`, sent by its own job. |
| **Brand** | The product a post or an account is for, by name (BRAND-001, BRAND-002). Holds the first comment its posts start with. A label, not a tenant. The owner calls these Spaces; screens and code say brand. |
| **Option** | A line of text set for one target, listed by the platform's `Rules`: a Discord forum post's title. |
| **Media** | An uploaded file. Reserved first, uploaded by the client, verified against storage on first use. |
| **Direct publish** | The server posts through the platform's API. |
| **Agent key** | A `pst_mcp_` key a person gives an AI assistant for the MCP endpoint. Its scope (read, draft, publish) is the most it may do; it never opens the API. |
| **Assisted publish** | The iOS app hands the post to the platform's app; the user sends it. WhatsApp and Reddit (`publisher.IsAssisted`). Several chosen at once are handed over one share sheet after another. |

In the UI, destinations are **stamps** and a published target gets a **postmark**. Keep the
vocabulary: "Publish" produces "Published"; "Not sent" means failed; "Draft" means the platform holds it
for its author, and gets no postmark.

## Traps already hit

- **MinIO images are gone** (Docker Hub repo deleted, quay.io needs auth). Local S3 is RustFS.
- **`.primary` inside a Form's Button is the tint.** Hierarchical styles resolve against the
  button's foreground, so a stamp row's every line turned gold. Use `Color.secondary` and
  `Brand.cream` there.
- **No `foregroundStyle` at the iOS app's root.** It overrides what the system colours itself:
  tab icons lost their shape, buttons lost the accent, and destructive rows lost their red. Cream
  goes on named text only (`Brand.cream`).
- **No UIKit in the iOS `App.init`.** Setting a `UINavigationBar` appearance there turned every
  control system blue, though the catalog's accent was right. It lives in `AppDelegate`.
- **`listRowBackground` does not inherit from a Form.** Each Section takes `.brandRow()`, or its rows
  fall back to the system's grey.
- **`app.screenshot()` leaves out the keyboard.** The area under it comes out black in a UI test's
  screenshot; use `XCUIScreen.main.screenshot()` to see what a person sees.
- **A cancelled SwiftUI task still makes its next call.** `try? await Task.sleep` returns at once
  when the view drops the task, and the request after it fails as cancelled, which `API.call`
  reports as an unreadable answer. `AppModel.run` ignores errors once `Task.isCancelled`; keep that
  in any new polling.
- **`AVAssetExportSession.fileLengthLimit` does not hold.** Asked for 6 MB it wrote 21. The iOS
  converter sets a bitrate itself and checks the size after.
- **`AVAssetReader.cancelReading()` from another thread can hang the read for good**; it
  did on the eighth cancel (2026-12-23). Raise a flag and stop between samples, as `Pump` in `VideoConverter.swift` does.
- **A share extension takes the sharing app's appearance and no accent colour.** `UIUserInterfaceStyle`
  and the catalog's accent do nothing there: grey text was unreadable on night and icons came out
  blue. `ShareViewController` sets both itself.
- **Photos never matches an activation rule that asks for two or more items** (iOS 27.2,
  2026-12-24), as a minimum count or as a predicate: the extension is just not offered.
- **Browser uploads need bucket CORS** (`PUT`, `Content-Type`, the app's origin). Locally the
  server sets it on boot; for R2 it is infrastructure. A missing rule fails silently at preflight.
- **oapi-codegen's chi server has no per-operation security hook.** Auth wraps every spec route,
  so anything public (`/healthz`) is registered outside the spec in `cmd/server`.
- **River:** `FetchPollInterval` must be at least `FetchCooldown` (100 ms) or the client refuses
  to start.
- **`ON DELETE RESTRICT` is checked immediately**, before sibling cascades run. It broke user
  deletion once; `TestDeletingAUserRemovesEverything` guards it.
- **`openapi-typescript` needs TypeScript 5's JS API.** TypeScript 7 is the native port without
  it; `web/` is pinned to 5.9. `npm run typecheck` does run the native port (`tsgo`, from
  `@typescript/native-preview`), installed next to 5.9, not instead of it.
- **`web/dist` is embedded at compile time.** After `npm run build`, rebuild the Go binary or the
  server keeps serving the old app.
- **A Taskfile command containing `: ` must be quoted.** Unquoted, YAML reads it as a mapping
  and Task refuses the whole file. `task check` was broken this way, unnoticed, until CI ran it.
- **Task ignores `platforms` on a `task:` call.** Put it on the task or on a `cmd:`. Guarding the
  call to `ios:gen` did nothing, so Linux CI ran Swift and failed only on runner images without it.
- **Discord forum and media channels** need `thread_name`; without it the webhook answers 400
  with error 220001. The publisher answers that by sending again with one (DSC-001). A webhook
  cannot tell what kind of channel it posts to, so there is nothing to detect when connecting.
- **LinkedIn post text is markup** ("little" format): `| { } @ [ ] ( ) < > # \ * _ ~` must be
  backslash-escaped or the post fails or renders as something else. `escapeText` does it.
- **OAuth redirect URLs must match exactly.** Each platform's developer app lists
  `PUBLIC_URL/oauth/{platform}/callback`; a different host, port or trailing slash is refused.
- **Meta's developer docs render client-side.** A plain fetch gets an empty shell; render the
  page in headless Chrome (CDP, `document.body.innerText`) to read it.
- **Transport errors carry the request URL.** `net/http` writes the full URL, query included,
  into a `*url.Error`. Threads takes tokens and the app secret in query strings, so its `call`
  strips the URL; `TestErrorsCarryNoSecrets` guards it. Do the same for any platform like it.
- **Vite wraps every dynamic `import()` in `__vitePreload`**, about 350 B gzip on the entry,
  and no setting removes it (`modulePreload: false` only drops the polyfill). Keep page wiring
  for a lazy feature inside the lazy module; `scripts/size-budget.mjs` holds the entry to its
  budget.
- **Gzip sizes differ between machines.** Node's zlib gave the same `web/dist` 0.6% more on CI's
  Linux runner than on a Mac, so a size budget set locally to the KiB failed CI. `--update` adds
  1% before rounding; leave that headroom when editing `size-budget.json` by hand.
- **River's unique jobs count completed ones.** `PublishArgs` is unique by its arguments, and
  `completed` is one of the default unique states, so queueing the same target again is
  silently dropped (`UniqueSkippedAsDuplicate`). A retry carries `retry: n` (WEB-001);
  `TestRetryTargetPublishesAgain` fails without it.
- **A missing symbol does not prove a file was left out of a build.** The linker dead-strips
  unused code, so `release-proof.sh` also checks that no `Mascot3DView.o` was compiled. Run it
  with `Beta` after changing an exclusion: it must fail there.
- **The 3D mascot's source has inside-out meshes** (the shell and the eyes: triangles and
  normals facing in). three drew them because the materials are double-sided; RealityKit
  ignores `doubleSided` and culled them, so on iOS the eyes vanished and the body went dark.
  `build_mascot3d.py` turns them round part by part (`right_side_out`: a part whose enclosed
  volume is negative; one material can hold both kinds); check a new source on iOS, not only
  the web. RealityKit's virtual camera also has no environment light, so the USD caps
  metalness at 0.3 and `Mascot3DView` adds a front fill light.
- **X spends a refresh token when it is used.** Each refresh answers with a new one; storing the
  old one again locks the account out at the next refresh. `x.Refresh` keeps the new one, and
  the worker seals it before publishing.
- **X's character count is not ours exactly.** `x_weighted` counts an emoji per code point (X
  counts any emoji as 2) and does not see a bare domain as a link (X does). The first refuses
  early, the second lets X refuse; both are written down in `countXWeighted`.
- **A TikTok upload is a draft, and its text goes nowhere.** `video.upload` puts a video in the
  account's inbox with no caption; the target ends `drafted`, never `published`. Once the last
  chunk is sent the publisher never returns a retryable error: a retry uploads the video again
  and leaves two drafts.
- **TikTok answers 200 with an error inside.** The token endpoint puts `error` in a 200 body, and
  the API wraps every answer in `{"data", "error": {"code": "ok"}}`. Read the code, not the status.
- **Production's Content-Security-Policy lives in the infra repo**, not here
  (`apps/postitheka/api/values-production.yaml`, `securityHeaders`). Locally there is none, so
  a new third-party script works on a laptop and is blocked in production: Google's sign-in
  button failed with "Sign-in could not be reached" until LuminaVaultInfra #667 allowed
  `accounts.google.com/gsi/`. Anything the page loads from another origin needs that file
  changed in the same release.
- **Platform research agents can be wrong.** Limits that came back unconfirmed from research
  (LinkedIn's text length, image size) were checked against the platform's own pages before
  going into `Rules()`.

## Handoff

Any laptop or session must be able to continue from GitHub alone. Nothing may depend on resuming an old chat.

**When you start:** run `git fetch`, read `docs/HANDOFF.md`, then look for work that is not on `main` yet: `gh pr list` (drafts are included) and `git branch -r --sort=-committerdate | head`. For work on a branch, that branch's `docs/HANDOFF.md` is newer than the one on `main`.

**While you work:**

- Push your branch after each finished step, and update your section of `docs/HANDOFF.md` in the same push. Do not leave it for the end: a session can stop without warning.
- Open a draft pull request at the first push, so the next session finds the branch.
- You may push your own feature branch and open its draft pull request without asking (owner, 2026-12-29). That covers nothing else: never force-push, never push to `main`, and ask before you merge, release or deploy.
- Unfinished work is pushed too. Say in the handoff what is unfinished and which tests did not run.
- Edit only your own section. Remove it once the work is merged and nothing is left.
- This repo is public: no secrets, personal details or private infrastructure.

**Android parity:** `docs/parity-checklist.md` lists what the iPhone app does. Tick a row only when a named test or flow asserts it, or a recorded side-by-side check with the iPhone passed. A change to the iPhone app that someone would notice adds a row or opens one again. There is no Android app yet.

## Agent working style

- Take the next open item in `BACKLOG.md` whose `Needs` are met. Update its status row when it
  changes. Never renumber IDs. Do not start an item marked **OPEN** or **Owner**: those wait for
  a human decision or action.
- Change the smallest surface that delivers the item. For a feature touching every layer, go in
  this order so the API stays the source of behaviour: spec, migration, queries, service,
  handler, web, then iOS.
- Do not add a platform as an empty stub or an interface "for later". A platform exists when
  its publisher passes tests against a stub of the real API, with dated `Rules`.
- Verify before saying done: `task check` passes; a UI change is looked at in a browser at
  1280 px, at 320 px and at 200% zoom, with no sideways scroll; a flow that crosses services is run end to end locally.
- Ask the owner before anything outward-facing or paid: deploying, merging to the infra repo,
  signing up for or paying for a platform API tier, using a real account or webhook, submitting
  for app review.
- Keep this file, `ARCHITECTURE.md` and `BACKLOG.md` true. A new platform, table, route or trap
  updates them in the same change.
