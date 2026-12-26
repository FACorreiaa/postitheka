# Postitheka architecture

How the system fits together and why. `CLAUDE.md` holds the rules; this file explains the
shape they produce. Update it in the same change as any new platform, table, route or process.

## Goals

1. Write once, publish to several platforms, and show per destination what happened.
2. Never post twice, and never lose a post silently: every target ends `published`, `drafted` or
   `failed` with a reason.
3. One deployable: a single Go binary serves the API, the web app and the publish workers.
4. Adding a platform is one package, with no changes to the rest of the system.

## System context

```text
 ┌──────────────┐   ┌──────────────┐
 │ Web composer │   │     iOS      │──share sheet──► WhatsApp app (assisted publish)
 └──────┬───────┘   └──────┬───────┘
        │ /v1 (bearer)     │ /v1 (bearer)
        ▼                  ▼
 ┌─────────────────────────────────────┐        ┌──────────────────────┐
 │ postitheka (one Go process)         │──API──►│ Discord, X, Meta,    │
 │  HTTP: /v1, /healthz, web app       │        │ TikTok (direct)      │
 │  River workers: publish jobs        │        └──────────────────────┘
 └──────┬──────────────────┬───────────┘
        │                  │ presign / stat / read
        ▼                  ▼
 ┌─────────────┐    ┌──────────────┐◄── PUT (presigned) ── clients
 │ PostgreSQL  │    │ R2 / RustFS  │
 │ app + River │    │ media bucket │
 └─────────────┘    └──────────────┘
```

Clients never call a platform's API. The single exception is assisted publish, where the iOS app
opens the platform's own app and the user sends the post. The server still records it, as a
target with no account and no job, which the phone completes with what happened.

## Process

`cmd/server` runs three things in one process:

- the HTTP server (chi): `/healthz` outside the spec, `/v1/*` from the spec behind bearer auth,
  `POST /v1/mcp` for AI assistants (MCP-001, its own key check), an unknown `/v1/*` path as a
  JSON 404, and everything else served by the embedded web app;
- the River client, working the `default` queue with `PUBLISH_WORKERS` concurrent jobs, plus an
  hourly sweep of unattached uploads and a ten-minute expiry of unreported handoffs (both also
  run at start);
- on boot in development, migrations and creation of the local bucket with its CORS rule.

Subcommands: `server migrate` applies the goose schema and then River's own migrations, and is
the in-cluster PreSync hook. `server user create EMAIL` mints an API token.

Shutdown stops HTTP first, then River with the remaining budget, so in-flight posts can finish:
a job cut off mid-request leaves its target `publishing`, and the next attempt fails it.

## Packages and boundaries

| Package | Owns | Must not |
| --- | --- | --- |
| `httpapi` | Wire types (generated), auth middleware, mapping errors to status codes | Hold rules or SQL |
| `mcp` | The MCP endpoint: agent-key auth, origin guard, its limits, one tool set per scope, each tool a call into `service` | Hold rules or SQL, or accept an API token |
| `service` | Accounts, uploads, post creation and validation, tokens | Know any platform's API |
| `publisher` | The `Publisher` interface, `Rules`, `Validate`, error classes, `Registry` | Import a platform package |
| `publisher/<platform>` | One platform: rules, connect, publish, error mapping | Touch the database |
| `jobs` | Running one target: load, decrypt, claim, publish, record. Sweeping unattached uploads | Validate posts (already done at the door) |
| `media` | Storage calls, presigned URLs, stable filenames | Decide what a platform accepts |
| `secretbox` | Sealing and opening credentials | Know what the credentials are |
| `idtoken` | Verifying Apple and Google ID tokens against the provider's public keys | Touch the database or issue tokens |
| `analytics` | Product events to PostHog, queued and dropped rather than blocking | Capture anything a person wrote |
| `db` | Generated queries | Be edited by hand |

## Data model

```text
users ─┬─< api_tokens       token_hash (sha256), last_used_at   (users.apple_sub, google_sub: unique)
       ├─< agent_keys       key_hash (sha256), display_prefix, scope (read|draft|publish), last_used_at, revoked_at
       ├─< accounts         platform, display_name, credentials (sealed, AAD = id), remote_id, brand, needs_reconnect_at
       ├─< brands           name (unique per user), default_first_comment
       ├─< oauth_states     state_hash (sha256), platform, verifier (sealed, AAD = hash), client
       ├─< media            object_key, content_type, size_bytes, verified_at
       └─< posts            text, first_comment, brand → brands (user_id, name), scheduled_at,
              │                 idempotency_key + request_hash
              ├─< post_media    (post_id, position) → media
              └─< post_targets  account_id → accounts (SET NULL), platform, status,
                                last_error, remote_id, remote_url, published_at,
                                options (what the author set for this destination),
                                comment_status, comment_remote_id, comment_url, comment_error
```

- Everything cascades from `users`: deleting a user deletes all of their data.
- `accounts.id` is generated in Go, because the credentials are sealed to it before the insert.
  A blob copied to another row does not open.
- Disconnecting an account sets `post_targets.account_id` to NULL and keeps the history;
  `platform` is copied onto the target for the same reason. An assisted target (WhatsApp, Reddit) has
  no account from the start: there is nothing to connect.
- `accounts.brand` is a label for the product an account posts for (BRAND-001). Clients filter
  the composer by it. It is not a tenant: every query is still scoped by `user_id` alone, and
  reconnecting an account keeps its brand.
- `brands` holds what a brand carries of its own (BRAND-002): its default first comment. A row is
  made the first time the name is put on an account, and names are exact ("Aaru" is not "aaru").
  `posts.brand` is the brand a post was written under; its key includes `user_id`, so a post
  cannot name another user's brand, and a rename in `brands` would follow into posts.
  `accounts.brand` has no key to the table, so the release before it can still write labels; a label without
  a record gets one when it is listed or posted under.
  Rows are never deleted on their own: `ListBrands` returns only those an account or a post
  carries. The default is filled in by the clients, where the person sees it; the server never
  adds it to a post.
- `accounts.remote_id` is the platform's id for what was connected (a LinkedIn member), unique
  per user and platform. Connecting it again replaces the credentials of the same row, so its
  post history stays attached; that is how an expired OAuth token is renewed. NULL for Discord.
- `oauth_states` holds a consent page that is open: the state is stored only as a hash and the
  PKCE verifier sealed to it. Taking a state deletes it; one older than 15 minutes is refused,
  and a user's abandoned ones are cleared when they start another.
- `posts.idempotency_key` is unique per user (partial index, NULLs allowed). `request_hash` is a
  SHA-256 of the request body, so a key reused for a different post is told apart from a retry.
- River's tables (`river_job` and the rest) live in the same database, so a job is inserted in
  the same transaction as its target.

## Post lifecycle

```text
 POST /v1/posts
   │ Idempotency-Key seen before? ── same body ──► 201 with that post (current status)
   │                              └─ other body ─► 422 on Idempotency-Key
   │ validate every target (rules + media verified in storage)
   ├── any issue ──► 422 { issues[] }        nothing stored
   │
   └── tx: posts + post_media + post_targets + river_job per target ── commit ──► 201
                                                    │ (at scheduled_at)
                                                    ▼
 target: pending ──claim──► publishing ──ok──► published (remote_id, remote_url)
            ▲                   ├── ok, Result.Draft ───────► drafted (the author posts it in the platform's app)
            ▲                   │
            └── retryable ──────┤ (River backoff, or RetryAfter → snooze)
                                ├── permanent ──────────────► failed (job cancelled)
                                └── last attempt (10) ──────► failed
 publishing found at job start (previous attempt died) ─────► failed "interrupted" (interrupted = true)

 failed, account still connected ──POST …/retry──► pending, new job (retry n)   (WEB-001)

 first comment (POST-002), only on a target whose platform takes one:
 comment pending ──(post published: comment_target job queued in the same tx)──claim──► posting
     ▲                                                         ├── ok ──────────► posted (comment_url)
     └── retryable (comment_error says why) ───────────────────┤
                                                               ├── permanent ───► failed
                                                               └── attempt 10 ──► failed
 post drafted (nothing public to comment under) ─────────────────────────────────► failed
 posting found at job start ──────────────────────────────────────────────────────► failed "interrupted"

 assisted target (no job): handing_off ──phone: sent──────► handed_off (published_at)
                               │      └─phone: not sent──► failed
                               └── no report in 1 h ──────► failed "never reported back"
```

An assisted post cannot be scheduled: the handoff happens on the phone, now. The phone reports
through `POST /v1/targets/{id}/handoff`, conditional on `handing_off`, so a repeat of the same
outcome is accepted and anything else is a 409. `expire_handoffs` runs every ten minutes and
fails handoffs older than an hour (the app was killed with the share sheet open); its message
says to check the app it was handed to, because the user may have tapped Send before the report was lost.

A repeat with a known key is answered before validation: the first post may have been accepted
under conditions that no longer hold, such as an account since disconnected. Two concurrent
requests with one key both validate, but the second insert waits on the unique index and fails;
its transaction, jobs included, rolls back and it answers with the first post. Keys do not
expire.

The claim (`MarkTargetPublishing`) is conditional on `pending`, so two runs of one job cannot
both publish. Outcomes are recorded with a context that survives the job's own timeout. River
jobs are unique by target id.

A first comment is one per post, the same for every destination (the owner's use: hashtags and
the link to the app). It is checked at the door against each destination that takes one
(`Rules.MaxCommentLength`); a destination that takes none publishes the post alone, which the
composer says on its stamp. Each target that takes it carries its own `comment_status`, and the
comment goes out in a `comment_target` job of its own, queued in the transaction that marks the
post published. It has the publish job's claim, interrupted rule and retry budget, and never
touches the post's own status, so a comment that fails or is retried never sends the post again.

Retry budget: 10 attempts with River's default backoff, which spans roughly a day. Publish time
limit, per post: 5 minutes plus one second per MiB of attached files, at most 30 minutes
(`publishBudget` in `internal/jobs/publish.go`). A text post that hangs frees its worker after
5 minutes; a 500 MiB video gets about 13. The job's own River timeout is 31 minutes, under the
hour after which River takes a running job for stuck. These are our own allowances; no real
upload has been timed. A publish still running when the process stops (`SHUTDOWN_TIMEOUT`,
30 seconds by default) is cut off and its target fails as interrupted, so a deploy in the middle
of a large upload costs that post.

## Publishers

```go
type Publisher interface {
    Platform() Platform
    Rules() Rules
    Publish(ctx, credentials []byte, post Post, media MediaSource) (Result, error)
}
```

- `credentials` are opaque bytes the publisher produced when connecting (JSON of its own shape).
- `MediaSource` gives `Open(key)` for platforms that take uploads (Discord) and `PublicURL(key,
  ttl)` for platforms that download media themselves (Instagram, Threads, TikTok pull-from-URL).
- Connecting by webhook is platform-specific (`discord.Connect`). An OAuth platform implements
  `publisher.OAuthConnector` (`AuthorizeURL`, `Exchange`) and shares one flow, below; both end in
  `service.storeAccount`. Where one consent grants several accounts (Facebook: one per Page), the
  publisher also implements `publisher.MultiConnector` (`ExchangeAll`) and each is stored.
- A publisher whose credentials expire implements `publisher.Refresher` (`NeedsRefresh`, no
  I/O; `Refresh`). The worker refreshes before claiming the target, holding `SELECT … FOR
  UPDATE` on the account and asking `NeedsRefresh` again once it has the lock, so a rotating
  refresh token (X) is spent once however many posts go out together. A `Permanent` refresh
  error fails the target with "reconnect the account"; anything else leaves it pending for a
  retry. Nothing was sent to the platform yet, so neither case risks a duplicate.
- A publisher that can post a first comment under its own post implements `publisher.Commenter`
  (`Comment(ctx, credentials, postID, text)`, where `postID` is the `RemoteID` Publish returned)
  and sets `Rules.MaxCommentLength`. A test holds every platform to doing both or neither.
  Discord's comment is the next webhook message, sent into the post's thread in a forum.
  Threads' is a reply (a text container with `reply_to_id`, processed and published like a
  post), Instagram's and Facebook's a `POST /{id}/comments` with `message`, Facebook's as the
  Page. Each Meta comment needs one more permission (`threads_manage_replies`,
  `instagram_business_manage_comments`, `pages_manage_engagement`), so an account connected
  before it was asked for must reconnect. The comment job allows 5 minutes, for Threads'
  processing wait. None of the three gives a link to the comment.
- `Rules` gives per-file limits (`MaxMediaBytes`, and `MaxVideoBytes` for video when it
  differs), `VideoAlone` for platforms that take a video only on its own, `MaxLinks` for
  platforms that cap distinct links, and `TextCounting` for platforms that count characters
  their own way. `TextCounting` is a named mode (`code_points`, `emoji_bytes`, `x_weighted`), not a function,
  because the web and iOS clients count too: each mode exists three times (Go `rules.go`,
  `web/src/rules.ts`, the kit's `Rules.swift`), tested against the same cases.
- Video limits (`MinVideoLength`, `MaxVideoLength`, `MinVideoAspect`, `MaxVideoAspect`,
  `MaxVideoWidth`; zero means none) are checked against what the client declared with the
  upload, because the server cannot measure a file. An undeclared value skips its check, and a
  declared one is not verified: the platform has the last word. These too exist three times.
- Registration is one line in `cmd/server/main.go`; `GET /v1/platforms` lists exactly the
  registered set with its rules.

### OAuth connect (built)

```text
 client ── POST /v1/accounts/{platform}/connect {client: web|ios} ──► server
        ◄── {authorize_url} ──  (state + PKCE verifier stored, 15 min)
 browser ──► platform consent page ──► GET /oauth/{platform}/callback?code&state  (no bearer)
                                       take state → Exchange(code) → storeAccount (upsert by remote_id)
        ◄── 303 /?connected=linkedin            (web)
            303 postitheka://connected?platform=linkedin  (iOS: ASWebAuthenticationSession ends)
            failures: connect_error / error = cancelled | expired | failed
```

The callback is outside the spec, like `/healthz`: it is a browser redirect with no bearer
token, and the state is what ties it to a user. It always answers with a redirect to the client
the flow started from, carrying a code, never a platform's message (that is logged). Redirect
URL: `PUBLIC_URL/oauth/{platform}/callback`, which each platform's developer app must list. A
platform is registered only when its client id and secret are set; `GET /v1/platforms` says
`connect: oauth` for it and clients show a Connect button.

### LinkedIn (built, against a stub)

Personal profile through "Share on LinkedIn" (`w_member_social`) and "Sign In with LinkedIn
using OpenID Connect" (`openid profile`, for the member id and name from `/v2/userinfo`). Both
self-serve. Code flow with the client secret; LinkedIn has no PKCE for server apps. Tokens last
60 days with no refresh token, so renewal is reconnecting. Every `/rest` call pins
`Linkedin-Version: 202610`; a sunset version answers 426 and is a code change.

Publish: images through `/rest/images?action=initializeUpload` then a PUT of the bytes; video
through `/rest/videos` (`initializeUpload` with the size, a PUT per byte range LinkedIn chooses,
keeping each ETag, `finalizeUpload`, then poll until `AVAILABLE`, at most 3 minutes); then
`POST /rest/posts` with `content.media` (one file) or `content.multiImage` (2 to 20 images).
The post URN comes back in `x-restli-id`; the link is `linkedin.com/feed/update/{urn}/`.
Commentary is LinkedIn's "little" format, so `| { } @ [ ] ( ) < > # \ * _ ~` are escaped, except
a `#` that starts a hashtag. Upload URLs come from LinkedIn's responses and are refused unless
they are https on a linkedin.com host, so the member's token never leaves LinkedIn. 401 →
permanent ("reconnect"); 429 → `Retry-After`, else wait for the daily reset at midnight UTC;
5xx → retry; other 4xx → permanent, except an upload LinkedIn has not finished taking in.

### Threads (built, against a stub)

The user's own profile through the Threads API (`threads_basic`, `threads_content_publish`,
and `threads_manage_replies` for the first comment),
with the Threads app id and secret. Authorize on `threads.com`, exchange on
`graph.threads.com`; no PKCE. The one-hour token is exchanged at once for a long-lived one (60
days), and `Refresher` renews it a week after each refresh; a refresh that fails while the
token has more than a day left keeps the current token rather than hold up a post. The user id
is a number past 2^53 and is read as `json.Number`.

A post is a container: `TEXT`, `IMAGE` or `VIDEO` with a presigned GET URL (an hour) that Meta
downloads, or a `CAROUSEL` of 2 to 20 item containers. Each container is polled until
`FINISHED` (3 minutes, inside the job's 5) before it is used; `ERROR` is permanent with Meta's
reason, `EXPIRED` and a timeout are retried. `threads_publish` is the only request that puts
anything on the profile, so when it fails without a 4xx answer the container is asked, on a
context of its own: `PUBLISHED` → success, `FINISHED` → retry, no answer → permanent "check
Threads before posting again". Tokens and the app secret travel in query strings and form
bodies where Meta's examples put them, so transport errors are stripped of their URL before
they can reach a log or `last_error`. Graph error codes: 190 → permanent ("reconnect"); 4, 17,
32, 613 or 429 → retry in an hour; 1, 2, 5xx → retry; anything else → permanent.

### Discord (built)

Incoming webhook: the URL is the credential. Connect checks the URL is one Discord issues
(https, a Discord host, `/api/webhooks/{id}/{token}`), then `GET`s it to confirm it exists and
to learn the name, guild and channel. Publish sends `POST ?wait=true` (without `wait`, a rejected
message still answers 204): JSON for text-only posts, otherwise multipart with `payload_json` and
`files[n]`, streamed from storage with an exact `Content-Length`. `allowed_mentions.parse = []`.
429 → `RetryAfter`; 5xx → retry; 401/404 → permanent ("webhook deleted"); other 4xx → permanent.

## Platform matrix

Checked dates matter: re-check a platform's docs before building it.

| Platform | Mode | Status | Notes |
| --- | --- | --- | --- |
| Discord | Direct (webhook) | **Built** | Checked 2026-10-22: 2,000 chars, 10 files, 20 MiB per file. No review. Forum and media channels get a `thread_name` from the target's `title` option or else the post's first line, sent after Discord refuses the plain message with error 220001; a forum that requires a tag still fails. |
| LinkedIn | Direct (OAuth 2.0) | **Built** (stub-tested) | Checked 2026-10-23: 3,000 characters, 20 images of 5 MB, or one MP4 up to 500 MB. Self-serve. Needs the owner's developer app to use. |
| Threads | Direct (OAuth, threads.com) | **Built** (stub-tested) | Checked 2026-10-23: 500 characters (emoji counted in UTF-8 bytes), 5 links, carousel of 2–20; JPEG/PNG 8 MB, MP4/MOV 1 GB. Testers before App Review; needs the owner's Threads app. |
| X | Direct (OAuth 2.0 PKCE) | **Built** (stub-tested) | Pay-per-use ($0.015 a post, $0.20 with a URL, 2026-10-23), billed to the developer app. Checked 2026-11-15: 280 weighted characters (`x_weighted`), 4 photos (JPG/PNG/WEBP, 5 MB) or 1 video (0.5 s to 20 min, 1:3 to 3:1; 1 GiB is our cap). Chunked upload in 4 MB segments. Tokens last 2 hours and the refresh token rotates. No idempotency key: an unanswered create is not retried. No GIF. |
| Reddit | Assisted (iOS share sheet) | **Built** (never tried on a device) | By hand by the owner's choice (2026-11-15): the API needs Reddit's approval and its documented part takes no images or video. The author picks the community and title in Reddit's app. The server sends nothing; it records the handoff the phone reports. |
| Facebook | Direct (Facebook Login) | **Built** (stub-tested) | Pages only; one account per Page shared at login. Checked 2026-11-15: text, photos (JPEG/PNG/GIF, 10 MB) singly or several in one post, or one MP4 by URL. Meta states no text, photo-count or video limit, so those are our caps (5,000 characters, 10 photos, 300 MB). Role holders before App Review; needs the owner's Meta app. |
| Instagram | Direct (Instagram Login) | **Built** (stub-tested) | Checked 2026-11-14: caption of 2,200 characters, no post without media, carousel of 2–20; JPEG only, 8 MB; a single video is a reel, MP4/MOV 300 MB; all media by URL (`PublicURL`). Business/Creator accounts, no Page needed. 100 posts in 24 hours. Role holders before App Review; needs the owner's Instagram app. |
| TikTok | Direct, to the inbox (Content Posting API, `video.upload`) | **Built** (stub-tested) | A video goes to the account's TikTok inbox and the target ends `drafted`: the author adds the caption and posts it in TikTok, so the post's text is not sent. Checked 2026-11-15: one video, MP4/MOV/WebM, at most 10 minutes, no side over 4096 px, pushed in 10 MB chunks; at most 5 unfinished drafts in 24 hours; access token 2 hours, refresh token 180 days. Our own cap: 1 GiB (TikTok takes 4 GB). No photos (pull from a verified domain only). Direct posting waits for TikTok's audit (TT-002); until then such posts are private-only. |
| WhatsApp | Assisted (iOS share sheet) | **Built** | No posting API exists. The server sends nothing; it records the handoff the phone reports. |

## Media flow

1. `POST /v1/media {content_type, size_bytes}`: the server checks that at least one registered
   platform accepts that type and size, writes a `media` row, and returns a 30-minute presigned
   PUT URL plus the headers to send (`Content-Type`). Key: `uploads/{user}/{media}.{ext}`.
   For a video the client also sends `duration_ms`, `width` and `height` as it read them from
   the file; they are kept on the row for the video limits.
2. The client PUTs the file straight to the bucket. The browser needs the bucket's CORS rule.
3. On first use in a post, the server `Stat`s the object: it must exist and its stored
   `Content-Type` must equal the declared one (a presigned PUT pins neither). The real size is
   recorded and `verified_at` set. After that the row is trusted.
4. At publish time the publisher streams the object (`Open`) or hands the platform a presigned
   GET URL (`PublicURL`). The bucket is private.

5. An upload not attached to any post 24 hours after it was reserved is deleted, row and
   object, by the hourly sweep (`jobs.SweepMediaWorker`). It locks candidates `FOR UPDATE SKIP
   LOCKED`, so a row a post is attaching at that moment is skipped and one the sweep holds cannot
   be attached; the delete re-checks that no post references the row. Objects are deleted
   before the rows commit, so a failure leaves rows without objects for the next sweep, never
   objects no row points to.

A deleted user's objects go with the user (MED-002): `Service.DeleteUser` empties
`uploads/{user id}/` before deleting the row, so a failure leaves the user in place to try
again, and once more after it, for an upload that landed in between. It works by key prefix, so
an object with no media row is removed too. A signed-in person runs it with `DELETE /v1/user`
(AUTH-003), the operator with `server user delete EMAIL` for someone who asks by email. The route
does not use the request's context: a closed tab would stop between the uploads and the rows. If
only the second pass over the bucket fails, the user is already gone, so the route answers 204 and
logs the prefix left to empty (`service.ErrUploadsRemain`). Not handled: an upload URL issued before the
deletion stays valid for its 30 minutes, and a file sent to it afterwards has no owner. Nor do database backups forget the user: the
infra repo's nightly dump is kept 30 days, and the first of each month is copied to `pg-monthly`
and kept 180 days (owner, 2026-12-22). The privacy page states both, so change them together.

## Auth

Bearer tokens: `pk_` + 32 random bytes, base64url. Only the SHA-256 is stored; lookup is by hash
and records `last_used_at`. The middleware runs before the request body is decoded.

A person gets one by signing in with Apple (AUTH-001) or Google (AUTH-002). The client asks the
provider for an ID token with a nonce it made (the provider gets the nonce's SHA-256 hex), then
sends the token and the raw nonce to `POST /auth/apple` or `POST /auth/google`, which are outside
the spec because auth wraps every spec route. `idtoken.Verifier` checks the RS256 signature
against the provider's published keys (cached for six hours, fetched again at most once a minute
for an unknown key id), the issuer, the audience (`APPLE_BUNDLE_IDS` and `APPLE_WEB_CLIENT_ID`;
`GOOGLE_IOS_CLIENT_IDS` and `GOOGLE_WEB_CLIENT_ID`), expiry and the nonce. No private key or
client secret is involved. The user is found by `users.apple_sub` or `users.google_sub`; failing
that, a user with the same email is claimed when the provider has verified it (one the CLI
made, or one the other provider made: Apple then Google with one address is one account);
failing that, one is created, which also needs a verified email. An email already tied to
another id at the same provider is refused. The answer is a fresh API token named
`apple-ios`, `apple-web`, `google-ios` or `google-web`. With no client id configured for a
provider its route answers 503 and the clients hide its button.

The operator still mints tokens with `server user create`; the token field stays on both sign-in
screens for that.

**Agent keys (MCP-001)** are a second, smaller credential, for AI assistants on `POST /v1/mcp`:
`pst_mcp_` + 32 random bytes, base64url, stored as a SHA-256 with its first 14 characters for the
person to tell keys apart. A person makes, lists and revokes them with their API token
(`/v1/agent-keys`). Each door refuses the other's prefix before any lookup, so an agent key never
opens the API and an API token never opens the MCP endpoint. A key's `scope` is the most it may
do and is chosen when it is made; `publish` is never a default. Revoking sets `revoked_at`, and
the lookup (`UseAgentKey`, which also records `last_used_at`) matches only keys without one. A .p8 key comes in only to revoke Apple's token when an account is deleted (AUTH-004), which is not built.

## API

All routes need `Authorization: Bearer`. The spec is `api/openapi.yaml`. Outside it:
`GET /healthz`, `GET /oauth/{platform}/callback`, `GET /client-config` and `POST /v1/mcp` (below). The last is what the
web app needs before anyone signs in (`{mascot3dModelUrl, appleWebClientId, googleWebClientId}`,
each null when unset); it is outside the
spec because auth wraps every spec route, and it holds nothing secret.

| Route | Does |
| --- | --- |
| `GET /v1/platforms` | Registered platforms and their rules |
| `GET /v1/accounts` | Connected accounts (never credentials). `needs_reconnect` is true once the platform has refused the account's credentials: the worker marks the account, fails what is queued for it without asking again, and `POST /v1/posts` refuses it. Connecting the account again clears it |
| `POST /v1/accounts/discord` | Connect a webhook; 400 if Discord does not recognise it |
| `POST /v1/accounts/{platform}/connect` | Start an OAuth connect: `{client}` → `{authorize_url}`; 404 if the platform does not connect by OAuth here |
| `PATCH /v1/accounts/{id}` | Set or clear the account's brand: `{brand}`, trimmed, at most 40 characters, empty clears it. A new name makes a brand |
| `GET /v1/brands` | The brands an account or a post carries, with their defaults |
| `PATCH /v1/brands/{id}` | Set or clear what a post's first comment starts as under the brand: `{default_first_comment}`, trimmed, at most 5000 characters |
| `DELETE /v1/accounts/{id}` | Disconnect; queued targets for it fail as "disconnected" |
| `POST /v1/media` | Reserve an upload, get a presigned PUT |
| `GET /v1/posts?limit=&brand=` | Newest first, with targets and media ids; with `brand`, only those written under it |
| `POST /v1/posts` | Validate, store and queue; 422 with every issue. `Idempotency-Key` makes retries safe. `assisted: ["whatsapp", "reddit"]` adds one handoff target each. `options` carries, per account id, what the platform's rules list under `options` (OPT-001). `brand` files the post under one of the user's brands; an unknown name is a 422 |
| `GET /v1/posts/{id}` | One post with per-target status |
| `PATCH /v1/posts/{id}` | Moves an unsent post: `{scheduled_at}`, a past time meaning now. 409 unless every target is still `pending`. The targets are replaced (new ids) and queued for the new time; the jobs for the old ones find nothing to send and stop |
| `DELETE /v1/posts/{id}` | Cancels an unsent post and removes it; 409 unless every target is still `pending`. Its queued jobs stop when they find no target, and the sweep removes its uploads. Nothing is deleted from a platform |
| `POST /v1/targets/{id}/handoff` | The phone reports an assisted target: `{sent}`; 409 unless it is still `handing_off` |
| `GET /v1/agent-keys` | The user's keys for AI assistants, revoked ones included; never the key itself |
| `POST /v1/agent-keys` | Make one: `{name, scope}` → `{key, agent_key}`; the key is shown once |
| `DELETE /v1/agent-keys/{id}` | Revoke at once; 404 if not the user's or already revoked |
| `DELETE /v1/user` | Deletes the signed-in user and everything they own, their tokens included. No undo; nothing is deleted from a platform |
| `POST /v1/targets/{id}/retry` | Sends a failed target again: back to `pending` and a new job in one transaction. 409 unless it is `failed` with its account still connected (an assisted target is sent again from the phone). The client warns first when `interrupted` says the post may be live |

Errors are `{message}`; validation errors are `{message, issues: [{account_id?, platform?,
field, message}]}`.

### MCP endpoint (MCP-001)

`POST /v1/mcp` is a remote MCP server: streamable HTTP, stateless (no session id; GET and
DELETE answer 405), JSON responses, built on `github.com/modelcontextprotocol/go-sdk`. The bearer
is an agent key; a refused one answers 401 with `WWW-Authenticate: Bearer realm="postitheka"`. A
request with an `Origin` header passes only from `PUBLIC_URL`; assistants call from their own
servers and send none. Same 1 MiB body cap and 30-second timeout as the API.

There is one MCP server per scope, built at start, and a request gets its key's: `tools/list`
shows only what the key may call, and each tool checks the scope again.

| Scope | Tools | Calls |
| --- | --- | --- |
| read | `list_accounts`, `list_platforms`, `list_posts`, `get_post` | `ListAccounts`, `Platforms` + `Rules`, `ListPosts`, `GetPost` |
| draft | + `check_post`, `create_draft` | `CheckPost` (the door's validation, nothing stored); create_draft also returns a composer link |
| publish | + `publish_post` | `CreatePost` with the idempotency key the tool requires |

`create_draft` stores and sends nothing: it checks the post and returns
`PUBLIC_URL/#draft=<base64url JSON>`, which the web composer reads once
(`web/src/draft-link.ts`), fills in and drops from the address bar. The fragment never reaches a
server. Files are not carried; there is no upload tool, and a post can use only files already
uploaded. Assisted destinations are not offered: a handoff happens on the phone.

## Clients

### Web (`web/`, built)

Vite + React + TypeScript, served by the Go binary from `web/dist` through `go:embed`. Types
come from the spec (`npm run api:gen`). Sign-in stores the token in `localStorage`. The composer
mirrors `publisher.Validate` per selected account as the user types, uploads with XHR for
progress, and disables Publish until every chosen destination would accept the post. It sends
an `Idempotency-Key` that stays the same while the post is unchanged, so pressing Publish again
after a dropped connection cannot post twice. The Sent
list polls every 2 seconds only while a target is `pending` or `publishing`.

In development Vite serves on :5173 and proxies `/v1` and `/client-config` to :8095.

**3D mascot (BRD-001, beta only).** `GET /client-config` carries `MASCOT_3D_MODEL_URL`; empty
means the flat mascot and nothing else downloads. `components/Mascot3D.tsx` draws the flat
mascot first, then, after first paint and only without reduced motion, Save-Data or a missing
WebGL, imports `lib/mascot3d/scene.ts`, the one module that imports three, as its own chunk.
The canvas replaces the flat image once a frame is drawn, pauses off-screen and in a hidden tab,
and is one WebGL context. `lib/mascot-motion.ts` is the pure motion driver
(`design/mascot-motion.json`). The model is built by `brand/tools/build_mascot3d.py` into
git-ignored `out/mascot3d/`; Vite serves that folder at `/mascot3d/` in development only, so it
never reaches `dist` or the binary. A beta deployment points the variable at a CDN (undecided).
`scripts/size-budget.mjs` holds the entry's gzip budget and the lazy total separately.

**First run (ONB-001).** A signed-in person with no account sees `FirstRun.tsx` in place of the
desk: one line on why, the same connect options as Accounts (`Connect.tsx`), and Skip for now.
It is derived from `GET /v1/accounts` (`first-run.ts`): shown only once the list has arrived
empty, gone as soon as it holds an account, and not shown again in the same session when the
last account is disconnected. The only state on the device is `postitheka.firstRun.skipped` in
`localStorage`, cleared on sign-out. Until the first list arrives a neutral "Loading…" stands
in for both (`awaitsFirstList`), so the desk does not flash before the first run replaces it; a
failed load falls back to the desk. The composer's empty state opens it again. Its own chunk,
like Settings, since only someone with no account loads it.

### Privacy and terms (`web/public/privacy/`, `web/public/terms/`)

Static HTML copied into `web/dist` by Vite and served by `web.Handler` as directories
(`/privacy/`, `/terms/`), so a platform reviewer's crawler reads them without JavaScript. They
share `web/public/legal.css`, which repeats the app's colour tokens. Both sign-in screens link to
them; the iOS app builds the links from `API_BASE_URL`. A change to what the server stores or
who it sends data to changes the privacy page in the same change (PRV-001).

`web/public/connect/` is the same kind of page: the public guide to connecting an AI assistant
(MCP-001). Web Settings links to it as "Full guide" and the iOS app opens it as "Learn more"
(`MCPSetup.guideURL`, from `API_BASE_URL`). It holds a copy of the Muse message with the
production URL; `web/src/connect-page.test.ts` fails if that copy drifts from `mcp-setup.ts`.

### iOS (`ios/`, built: composer, Sent, accounts, WhatsApp handoff)

SwiftUI, iOS 18. `PostithekaKit` (a local Swift package) holds everything testable without a
simulator: the client generated from the spec by `swift-openapi-generator` (output committed,
checked by `task ios:check`), the rules mirror, the Keychain token store, uploads and the
`Composer` model. The app target is views, and what needs UIKit: picking files, the share sheet,
and work that outlasts the screen (`BackgroundWork.swift`). The base URL comes from the build configuration
(`API_BASE_URL` in `ios/Config/*.xcconfig`); the app holds no secret but the user's token, in
the Keychain.

Sign-in (AUTH-001, AUTH-002): Apple through `AuthenticationServices`, Google through the
GoogleSignIn package (10.1.0, pinned exactly; the app target's only third-party dependency, kept
out of the kit so `swift test` stays light). Its client id and return URL scheme come from
`GOOGLE_IOS_CLIENT_ID` and `GOOGLE_IOS_URL_SCHEME` in the xcconfigs, through `Config/Info.plist`.

Build configurations: Debug (local server), **Beta** (Release optimisations plus the `BETA`
compilation condition, for TestFlight) and Release (the App Store). The 3D mascot (BRD-001)
compiles into Debug and Beta only: `SignInView` picks it under `#if DEBUG || BETA`, and
`Release.xcconfig` excludes `Mascot3DView.swift`, `Mascot.usdz` and `mascot-motion.json`
(`EXCLUDED_SOURCE_FILE_NAMES`; the app target is a synchronized folder, so that is the lever).
`ios/tools/release-proof.sh` builds Release and fails if any of them got in. The motion driver
is `MascotMotion` in PostithekaKit, tested with the web's numbers.

First run (ONB-001): the same rules as the web, in `FirstRun` (PostithekaKit, tested), with the
skip in `UserDefaults`. `SignedInView` shows a neutral progress view until the first accounts
list arrives (`FirstRun.isPending`; a failed load falls back to the tabs), then `FirstRunView` in
place of the tabs while it is empty and not skipped; `ConnectDestinations` is the connect section
it shares with Accounts. Its one line says that WhatsApp and Reddit need no account.

Beta and Release talk to production; Debug talks to the local server. TestFlight builds come
from `ios/tools/testflight.sh`: an archive of Beta through the shared `Postitheka` scheme,
build number from the UTC time, exported and uploaded with `ios/tools/ExportOptions.plist`. The
privacy manifest is `ios/Postitheka/PrivacyInfo.xcprivacy`.

WhatsApp and Reddit: after the server accepts a post with `assisted`, the app opens the share
sheet with the text and media and reports the outcome through the handoff route. Sent means
`completed` on that platform's own share extension: WhatsApp's by its exact identifier,
Reddit's by the prefix `com.reddit.Reddit.` (the app's identifier from the App Store,
2026-11-15; the extension's own name has not been read off a device). With both chosen, the
sheets open one after the other, each reported alone (`ShareSheet.swift`, `Composer.handoffs`).

Videos (IOS-004) are converted on the device, so the server never needs ffmpeg. `VideoPlan` (kit,
pure) decides from the platforms' `Rules`, naming none of them: leave the file, copy it into an
MP4, or encode it to H.264/AAC.
- **Codec and pixels follow every platform the server offers**, chosen or not, so one file suits
  a stamp chosen later. **File size follows only the stamps chosen at that moment:** 20 MiB for
  Discord would spoil the video for the rest. It never goes over what the roomiest platform
  takes, since the server reserves nothing bigger. Stamps come after media in the composer, so when
  one finds the video too heavy the composer offers "Make the video fit", which converts the
  original again and uploads that. A video that would need less than 250 kbit/s is not offered.
- `VideoConverter` reads and writes with `AVAssetReader` and `AVAssetWriter`, not
  `AVAssetExportSession`, whose `fileLengthLimit` does not hold. It turns the picture upright,
  brings HDR down to Rec. 709 and copies no metadata, so where a video was recorded stays on the
  phone. A file it cannot convert is uploaded as it is, for the stamps to judge.
- iOS takes the encoder from an app off screen; `ForegroundConverter` starts again on return.

Uploads (IOS-004) run in one background `URLSession` (`BackgroundUploader.shared`): the system
carries them while the app is suspended and wakes it when they end. A 403 means the presigned
address expired before the system got to it, so the composer reserves again, once. If iOS ends
the app itself the draft is lost, since it lives in memory; the next launch cancels what is left
and empties the attachments folder, and the server sweeps the rest.

Sharing to the app (IOS-005): `PostithekaShare`, a share extension for photos and videos, copies
what it is given into the app group's folder and says to open Postitheka. The app attaches the
files the next time it is on screen, in `AppModel.takeShared`, once the person is signed in and
the platforms' rules are loaded.
- **The extension does nothing else.** No decoding, no converting, no uploading and no token: it
  gets little memory and is ended early. It links `PostithekaInbox`, not the kit.
- **It does not open the app.** Apple supports that only from Today and iMessage extensions; the
  known way round it is undocumented.
- `SharedInbox` copies under a hidden name and then renames, and moves a file out before it is
  used, so nothing is taken half written or attached twice. Signing out empties it.
- **The alternative, tried on 2026-12-24:** with no extension, declaring in `CFBundleDocumentTypes`
  that the app opens images puts it in Photos' share sheet and a tap opens the app with a copy.
  Photos offers that for one item only, and prefers the extension when there are both.
- Colours live in `ios/Shared`, compiled into both.

## Deployment (planned)

The `maat` cluster through `~/Work/production/platform/infra` (ArgoCD auto-syncs `main`):
one Deployment running the image with `GO_ENV=production` and `AUTO_MIGRATE=false`, a PreSync
Job running `server migrate`, a Service on :8095. Readiness is `/health/ready` (pings Postgres;
`/healthz` is the same check), liveness is `/health/live` (no database), so a database outage
takes the pod out of the Service without restarting it in the middle of a publish. `server
migrate` loads only `DATABASE_URL`, so the hook does not depend on the app's other secrets.
`SHUTDOWN_TIMEOUT` (default 30s) bounds how long requests and running publish jobs get after
SIGTERM; the Deployment's grace period must be longer. Secrets sealed for the `horus` namespace:
`DATABASE_URL`, `TOKEN_ENCRYPTION_KEY`, S3 keys. R2 bucket with the CORS rule and, later, a
lifecycle rule for unattached uploads. The Image workflow opens a promote PR on the infra repo
for each image; merging it is the deploy.

The image is multi-stage: Node builds `web/dist`, Go builds a static binary, Alpine runs it
(about 40 MB).

## Security notes

- Webhook URLs are validated to Discord's own hosts before the server ever requests them, so
  the server cannot be turned into a proxy (SSRF).
- Credentials: AES-256-GCM with the row id as associated data; a version byte allows key
  rotation later. Losing `TOKEN_ENCRYPTION_KEY` orphans every connected account.
- Uploaded type is checked against storage, not trusted from the client.
- Platforms that download media (Threads) get a presigned GET for that one object, valid an
  hour; the bucket stays private.
- OAuth: single-use state, stored hashed, 15 minutes; PKCE verifier sealed; client secrets only in
  the environment; the callback redirects only to the app's own `/` or the `postitheka://`
  scheme, never to a URL taken from the request.
- Rate limits (OPS-002) are token buckets in the process's memory (`internal/ratelimit`), each
  per minute: 30 posts and 120 upload reservations per user, 30 failed authentications per
  address, 120 requests per address on the routes with no token (`/oauth/.../callback`,
  `/client-config`). Past a limit the answer is 429 with `Retry-After`. Only failed
  authentication is counted by address, so a signed-in user is never held up by a neighbour.
  The address is the last entry of `X-Forwarded-For`, the one the ingress wrote. In memory is
  right for one replica; a second would double every allowance. The numbers are judgement, not
  measurement.
- API request bodies are capped at 1 MiB and handlers at 30 seconds (`cmd/server`).
- The MCP endpoint has its own buckets (`mcp.DefaultLimits`): 30 refused keys per address, 120
  requests per key and 30 `publish_post` calls per user, each per minute. An assistant and the
  person's own clients therefore each have the post allowance. A key handed to an assistant can
  do no more than its scope, and nothing a key can do touches accounts, uploads or other keys.
- Analytics (`POSTHOG_API_KEY`, empty means off) records four events, keyed by user id:
  `signed_up` (a user row created), `account_connected` (platform), `target_published`
  (platform, attempt) and `target_failed` (platform, a coarse reason such as `rejected` or
  `interrupted`). Never an email, post text, or a platform's error text.
