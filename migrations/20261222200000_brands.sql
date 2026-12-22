-- +goose Up

-- BRAND-002: a brand gets a record of its own, so it can hold defaults and a
-- post can remember which one it was written under. Still a label, not a
-- tenant: a brand belongs to one user and shares nothing.
--
-- A brand is known by its name, exactly as typed: clients already treat "Aaru"
-- and "aaru" as two, and labels made before this may hold both.
CREATE TABLE brands (
    id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id               uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name                  text NOT NULL,
    -- Filled in as the first comment (POST-002) when composing under the
    -- brand. NULL is none.
    default_first_comment text,
    created_at            timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, name)
);

INSERT INTO brands (user_id, name)
SELECT DISTINCT user_id, brand FROM accounts WHERE brand IS NOT NULL;

-- The key carries user_id, so a post cannot name another user's brand. NULL is
-- a post written under none, which is every post made before this.
--
-- accounts.brand stays plain text with no key to this table: the release
-- before this one writes it without knowing brands exist, and must keep
-- working while a deploy rolls out or is rolled back.
ALTER TABLE posts
    ADD COLUMN brand text,
    ADD CONSTRAINT posts_brand_fkey FOREIGN KEY (user_id, brand)
        REFERENCES brands (user_id, name) ON UPDATE CASCADE ON DELETE SET NULL (brand);

CREATE INDEX posts_user_id_brand_created_at_idx ON posts (user_id, brand, created_at DESC) WHERE brand IS NOT NULL;

-- +goose Down

ALTER TABLE posts DROP COLUMN brand;

DROP TABLE brands;
