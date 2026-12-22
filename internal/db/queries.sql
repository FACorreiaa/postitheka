-- name: CreateUser :one
INSERT INTO users (email) VALUES ($1)
RETURNING *;

-- name: GetUserByEmail :one
SELECT * FROM users WHERE email = $1;

-- name: GetUserByAppleSub :one
SELECT * FROM users WHERE apple_sub = $1;

-- name: CreateAppleUser :one
INSERT INTO users (email, apple_sub) VALUES ($1, $2)
RETURNING *;

-- Claims a user made before Apple sign-in for the Apple id with the same email. Only a row
-- with no Apple id yet: one already claimed belongs to someone else's Apple id.
-- name: ClaimUserForApple :one
UPDATE users SET apple_sub = $2 WHERE email = $1 AND apple_sub IS NULL
RETURNING *;

-- name: GetUserByGoogleSub :one
SELECT * FROM users WHERE google_sub = $1;

-- name: CreateGoogleUser :one
INSERT INTO users (email, google_sub) VALUES ($1, $2)
RETURNING *;

-- Claims a user with the same email for a Google id, as ClaimUserForApple does: one the CLI
-- made, or one made by Apple sign-in. Only a row with no Google id yet.
-- name: ClaimUserForGoogle :one
UPDATE users SET google_sub = $2 WHERE email = $1 AND google_sub IS NULL
RETURNING *;

-- Everything a user owns goes with the row: tokens, accounts, posts, targets,
-- media rows, OAuth states. The objects in the bucket do not; DeleteUser in
-- the service removes those.
-- name: DeleteUser :execrows
DELETE FROM users WHERE id = $1;

-- name: CreateAPIToken :exec
INSERT INTO api_tokens (user_id, token_hash, name) VALUES ($1, $2, $3);

-- Resolves a token and records its use in one statement, so authenticating a
-- request costs one round trip.
-- name: UseAPIToken :one
UPDATE api_tokens SET last_used_at = now()
WHERE token_hash = $1
RETURNING user_id;

-- name: CreateAccount :one
INSERT INTO accounts (id, user_id, platform, display_name, credentials, remote_id)
VALUES ($1, $2, $3, $4, $5, $6)
RETURNING id, user_id, platform, display_name, created_at, brand, needs_reconnect_at;

-- name: GetAccountByRemoteID :one
SELECT id, user_id, platform, display_name, created_at, brand, needs_reconnect_at
FROM accounts
WHERE user_id = $1 AND platform = $2 AND remote_id = $3;

-- name: ReplaceAccountCredentials :one
UPDATE accounts SET credentials = $3, display_name = $4, needs_reconnect_at = NULL
WHERE id = $1 AND user_id = $2
RETURNING id, user_id, platform, display_name, created_at, brand, needs_reconnect_at;

-- Held while credentials are refreshed, so two jobs for one account do not
-- both spend a refresh token that rotates.
-- name: LockAccountCredentials :one
SELECT credentials FROM accounts WHERE id = $1 FOR UPDATE;

-- The first time only: the time says since when, and a later failure for the
-- same dead credentials is not news.
-- name: MarkAccountNeedsReconnect :exec
UPDATE accounts SET needs_reconnect_at = now()
WHERE id = $1 AND needs_reconnect_at IS NULL;

-- name: UpdateAccountCredentials :exec
UPDATE accounts SET credentials = $2 WHERE id = $1;

-- name: CreateOAuthState :exec
INSERT INTO oauth_states (state_hash, user_id, platform, verifier, client)
VALUES ($1, $2, $3, $4, $5);

-- Taking a state deletes it, so a callback replayed with the same state
-- finds nothing.
-- name: TakeOAuthState :one
DELETE FROM oauth_states
WHERE state_hash = $1 AND platform = $2
RETURNING *;

-- name: DeleteStaleOAuthStates :exec
DELETE FROM oauth_states WHERE user_id = $1 AND created_at < $2;

-- name: ListAccounts :many
SELECT id, user_id, platform, display_name, created_at, brand, needs_reconnect_at
FROM accounts
WHERE user_id = $1
ORDER BY created_at;

-- name: GetAccountsByIDs :many
SELECT id, user_id, platform, display_name, created_at, brand, needs_reconnect_at
FROM accounts
WHERE user_id = $1 AND id = ANY(sqlc.arg(ids)::uuid[]);

-- name: SetAccountBrand :one
UPDATE accounts SET brand = $3
WHERE id = $1 AND user_id = $2
RETURNING id, user_id, platform, display_name, created_at, brand, needs_reconnect_at;

-- Finds or makes the brand: one named on a second account is the same brand.
-- name: EnsureBrand :exec
INSERT INTO brands (user_id, name) VALUES ($1, $2)
ON CONFLICT (user_id, name) DO NOTHING;

-- Makes the records missing for labels already on accounts. The release before
-- brands had records writes the label alone, during a deploy or a rollback.
-- name: EnsureAccountBrands :exec
INSERT INTO brands (user_id, name)
SELECT DISTINCT a.user_id, a.brand::text FROM accounts a
WHERE a.user_id = $1 AND a.brand IS NOT NULL
ON CONFLICT (user_id, name) DO NOTHING;

-- Only brands in use. One that was mistyped and corrected keeps its row, with
-- its defaults if it had any, and is offered again only once something
-- carries it.
-- name: ListBrands :many
SELECT b.* FROM brands b
WHERE b.user_id = $1
  AND (EXISTS (SELECT 1 FROM accounts a WHERE a.user_id = b.user_id AND a.brand = b.name)
    OR EXISTS (SELECT 1 FROM posts p WHERE p.user_id = b.user_id AND p.brand = b.name))
ORDER BY lower(b.name), b.name;

-- A label on an account counts before its record exists; see EnsureAccountBrands.
-- name: BrandExists :one
SELECT EXISTS (
    SELECT 1 FROM brands b WHERE b.user_id = sqlc.arg(user_id) AND b.name = sqlc.arg(name)::text
    UNION ALL
    SELECT 1 FROM accounts a WHERE a.user_id = sqlc.arg(user_id) AND a.brand = sqlc.arg(name)::text
);

-- name: SetBrandDefaults :one
UPDATE brands SET default_first_comment = $3
WHERE id = $1 AND user_id = $2
RETURNING *;

-- name: DeleteAccount :execrows
DELETE FROM accounts WHERE id = $1 AND user_id = $2;

-- name: CreateMedia :exec
INSERT INTO media (id, user_id, object_key, content_type, size_bytes, duration_ms, width, height)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8);

-- name: GetMediaByIDs :many
SELECT * FROM media
WHERE user_id = $1 AND id = ANY(sqlc.arg(ids)::uuid[]);

-- name: MarkMediaVerified :exec
UPDATE media SET verified_at = now(), size_bytes = $2, content_type = $3
WHERE id = $1;

-- Not scoped by user: the sweep is the system cleaning up after everyone.
-- SKIP LOCKED passes over a row a post is attaching right now (the post_media
-- insert holds a key-share lock on it), and FOR UPDATE stops one being
-- attached while the sweep holds it.
-- name: LockUnattachedMedia :many
SELECT m.id FROM media m
WHERE m.created_at < $1
  AND NOT EXISTS (SELECT 1 FROM post_media pm WHERE pm.media_id = m.id)
ORDER BY m.created_at
LIMIT $2
FOR UPDATE OF m SKIP LOCKED;

-- The NOT EXISTS is checked again with a fresh snapshot: a post that
-- committed between the lock query's snapshot and its lock would otherwise
-- have its media deleted, and post_media cascades.
-- name: DeleteUnattachedMedia :many
DELETE FROM media m
WHERE m.id = ANY(sqlc.arg(ids)::uuid[])
  AND NOT EXISTS (SELECT 1 FROM post_media pm WHERE pm.media_id = m.id)
RETURNING m.object_key;

-- name: CreatePost :one
INSERT INTO posts (user_id, text, first_comment, scheduled_at, idempotency_key, request_hash, brand)
VALUES ($1, $2, $3, $4, $5, $6, $7)
RETURNING *;

-- name: AddPostMedia :exec
INSERT INTO post_media (post_id, media_id, position) VALUES ($1, $2, $3);

-- name: CreatePostTarget :one
INSERT INTO post_targets (post_id, account_id, platform, options, comment_status)
VALUES ($1, $2, $3, $4, sqlc.narg(comment_status))
RETURNING *;

-- name: CreateAssistedTarget :one
INSERT INTO post_targets (post_id, platform, status) VALUES ($1, $2, 'handing_off')
RETURNING *;

-- name: GetTargetForUser :one
SELECT t.* FROM post_targets t
JOIN posts p ON p.id = t.post_id
WHERE t.id = $1 AND p.user_id = $2;

-- Conditional on handing_off, so a late or repeated report cannot overwrite
-- an outcome already recorded.
-- name: CompleteHandoff :one
UPDATE post_targets t
SET status = sqlc.arg(status),
    last_error = sqlc.narg(last_error),
    published_at = CASE WHEN sqlc.arg(status) = 'handed_off' THEN now() END,
    updated_at = now()
FROM posts p
WHERE t.id = sqlc.arg(id) AND p.id = t.post_id AND p.user_id = sqlc.arg(user_id)
  AND t.status = 'handing_off'
RETURNING t.*;

-- A handoff the phone never reported (app killed with the share sheet open)
-- would otherwise wait forever.
-- name: ExpireHandoffs :execrows
UPDATE post_targets
SET status = 'failed', last_error = sqlc.arg(last_error), updated_at = now()
WHERE status = 'handing_off' AND updated_at < sqlc.arg(cutoff);

-- name: GetPost :one
SELECT * FROM posts WHERE id = $1 AND user_id = $2;

-- The post's row lock is what a cancel or a reschedule holds while it decides:
-- two of them for one post run one after the other.
-- name: LockPost :one
SELECT * FROM posts WHERE id = $1 AND user_id = $2 FOR UPDATE;

-- Locked so that a publish job about to claim one of these targets waits for
-- the cancel or reschedule to finish, then finds the row gone and stops.
-- name: LockPostTargets :many
SELECT * FROM post_targets WHERE post_id = $1 ORDER BY platform, id FOR UPDATE;

-- name: DeletePost :exec
DELETE FROM posts WHERE id = $1;

-- name: DeletePostTargets :exec
DELETE FROM post_targets WHERE post_id = $1;

-- name: SetPostScheduledAt :exec
UPDATE posts SET scheduled_at = $2 WHERE id = $1;

-- name: GetPostByIdempotencyKey :one
SELECT * FROM posts WHERE user_id = $1 AND idempotency_key = $2;

-- name: ListPosts :many
SELECT * FROM posts
WHERE user_id = $1
ORDER BY created_at DESC
LIMIT $2;

-- name: ListPostsByBrand :many
SELECT * FROM posts
WHERE user_id = $1 AND brand = sqlc.arg(brand)::text
ORDER BY created_at DESC
LIMIT $2;

-- name: ListPostTargets :many
SELECT * FROM post_targets
WHERE post_id = ANY(sqlc.arg(post_ids)::uuid[])
ORDER BY post_id, platform, id;

-- name: ListPostMedia :many
SELECT pm.post_id, m.*
FROM post_media pm
JOIN media m ON m.id = pm.media_id
WHERE pm.post_id = ANY(sqlc.arg(post_ids)::uuid[])
ORDER BY pm.post_id, pm.position;

-- Everything the publish job needs, in one read. LEFT JOIN because the
-- account may have been disconnected since the post was made.
-- name: GetTargetForPublish :one
SELECT
    t.id, t.post_id, t.account_id, t.platform, t.status, t.options,
    p.user_id, p.text,
    a.credentials, a.needs_reconnect_at
FROM post_targets t
JOIN posts p ON p.id = t.post_id
LEFT JOIN accounts a ON a.id = t.account_id
WHERE t.id = $1;

-- The claim before a request goes out. Conditional on 'pending' so that two
-- runs of the same job cannot both get past it.
-- name: MarkTargetPublishing :execrows
UPDATE post_targets SET status = 'publishing', updated_at = now()
WHERE id = $1 AND status = 'pending';

-- drafted: the platform holds the post for its author to finish there.
-- Returns the comment's status, so the caller knows whether one follows.
-- name: MarkTargetPublished :one
UPDATE post_targets
SET status = CASE WHEN sqlc.arg(draft)::boolean THEN 'drafted' ELSE 'published' END,
    remote_id = sqlc.narg(remote_id), remote_url = sqlc.narg(remote_url), last_error = NULL,
    published_at = now(), updated_at = now()
WHERE id = sqlc.arg(id)
RETURNING comment_status;

-- Everything the comment job needs (POST-002). LEFT JOIN because the account
-- may have been disconnected since the post went out.
-- name: GetTargetForComment :one
SELECT
    t.id, t.platform, t.status, t.remote_id, t.comment_status, t.account_id,
    p.user_id, p.first_comment,
    a.credentials, a.needs_reconnect_at
FROM post_targets t
JOIN posts p ON p.id = t.post_id
LEFT JOIN accounts a ON a.id = t.account_id
WHERE t.id = $1;

-- The claim before the comment goes out, as MarkTargetPublishing is for the
-- post: two runs of the same job cannot both get past it.
-- name: MarkCommentPosting :execrows
UPDATE post_targets SET comment_status = 'posting', updated_at = now()
WHERE id = $1 AND comment_status = 'pending';

-- name: MarkCommentPosted :exec
UPDATE post_targets
SET comment_status = 'posted', comment_remote_id = sqlc.narg(remote_id), comment_url = sqlc.narg(url),
    comment_error = NULL, updated_at = now()
WHERE id = sqlc.arg(id);

-- name: MarkCommentPending :exec
UPDATE post_targets SET comment_status = 'pending', comment_error = $2, updated_at = now()
WHERE id = $1;

-- name: MarkCommentFailed :exec
UPDATE post_targets SET comment_status = 'failed', comment_error = $2, updated_at = now()
WHERE id = $1;

-- name: MarkTargetPending :exec
UPDATE post_targets SET status = 'pending', last_error = $2, updated_at = now()
WHERE id = $1;

-- interrupted: the attempt died mid-request, so the post may be live.
-- name: MarkTargetFailed :exec
UPDATE post_targets
SET status = 'failed', last_error = sqlc.narg(last_error), interrupted = sqlc.arg(interrupted), updated_at = now()
WHERE id = sqlc.arg(id);

-- Conditional on failed and on the account still being there, so a retry can
-- never reach a target that is on its way or already published. retries goes
-- up so the new job's arguments differ from every earlier job's: River keeps
-- one job per set of arguments, completed ones included.
-- name: RetryTarget :one
UPDATE post_targets t
SET status = 'pending', last_error = NULL, interrupted = false, retries = t.retries + 1, updated_at = now()
FROM posts p
WHERE t.id = sqlc.arg(id) AND p.id = t.post_id AND p.user_id = sqlc.arg(user_id)
  AND t.status = 'failed' AND t.account_id IS NOT NULL
RETURNING t.*;

-- MCP-001: keys for AI assistants on /v1/mcp.

-- name: CreateAgentKey :one
INSERT INTO agent_keys (user_id, name, display_prefix, key_hash, scope)
VALUES ($1, $2, $3, $4, $5)
RETURNING *;

-- Revoked keys are listed too, so a person can see what they turned off and
-- when; they stay unusable.
-- name: ListAgentKeys :many
SELECT * FROM agent_keys
WHERE user_id = $1
ORDER BY created_at DESC;

-- name: RevokeAgentKey :execrows
UPDATE agent_keys SET revoked_at = now()
WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL;

-- name: GetAgentKey :one
SELECT * FROM agent_keys WHERE id = $1 AND user_id = $2;

-- Resolves a key and records its use in one statement, as UseAPIToken does. A
-- revoked key matches nothing.
-- name: UseAgentKey :one
UPDATE agent_keys SET last_used_at = now()
WHERE key_hash = $1 AND revoked_at IS NULL
RETURNING id, user_id, scope;
