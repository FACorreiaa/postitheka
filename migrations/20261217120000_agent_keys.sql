-- +goose Up

-- MCP-001: keys an AI assistant uses on /v1/mcp. Apart from api_tokens on
-- purpose: an api token is a whole session (it can connect accounts, delete
-- posts, mint uploads), and a key handed to an assistant must be able to do
-- less than that. Only the SHA-256 is stored; display_prefix is the start of
-- the key, enough for a person to tell their keys apart, never enough to use.
--
-- scope is the most a key may do: read sees accounts, platforms and posts;
-- draft also checks a post and prepares it for the composer; publish also
-- sends a post. Publish is never a default: it is chosen when the key is made.
CREATE TABLE agent_keys (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id        uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name           text NOT NULL,
    display_prefix text NOT NULL,
    key_hash       bytea NOT NULL UNIQUE,
    scope          text NOT NULL CHECK (scope IN ('read', 'draft', 'publish')),
    created_at     timestamptz NOT NULL DEFAULT now(),
    last_used_at   timestamptz,
    revoked_at     timestamptz
);

CREATE INDEX agent_keys_user_id_idx ON agent_keys (user_id, created_at DESC);

-- +goose Down

DROP TABLE agent_keys;
