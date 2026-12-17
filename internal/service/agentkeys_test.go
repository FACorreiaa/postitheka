package service_test

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/FACorreiaa/postitheka/internal/service"
)

func TestAgentKeysAreHashedScopedAndRevocable(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")

	key, row, err := e.svc.IssueAgentKey(ctx, alice, "  Muse  ", service.ScopeDraft)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(key, service.AgentKeyPrefix) || row.Name != "Muse" || row.Scope != "draft" {
		t.Fatalf("key %q row %+v", key[:len(service.AgentKeyPrefix)], row)
	}
	if !strings.HasPrefix(key, row.DisplayPrefix) || len(row.DisplayPrefix) >= len(key)/2 {
		t.Fatalf("display prefix %q gives away too much or is not the key's start", row.DisplayPrefix)
	}
	// Only the hash is stored: the key appears in no column.
	var plain int
	_ = e.pool.QueryRow(ctx, `SELECT count(*) FROM agent_keys WHERE key_hash = convert_to($1, 'UTF8') OR name = $1 OR display_prefix = $1`, key).Scan(&plain)
	if plain != 0 {
		t.Fatal("the key is stored in plain text")
	}

	caller, err := e.svc.AuthenticateAgent(ctx, key)
	if err != nil || caller.UserID != alice || caller.Scope != service.ScopeDraft || caller.KeyID != row.ID {
		t.Fatalf("authenticate: %+v, %v", caller, err)
	}
	keys, _ := e.svc.ListAgentKeys(ctx, alice)
	if len(keys) != 1 || !keys[0].LastUsedAt.Valid {
		t.Fatalf("last_used_at not recorded: %+v", keys)
	}

	// An agent key is not an API token, and an API token is not an agent key.
	if _, err := e.svc.Authenticate(ctx, key); !errors.Is(err, service.ErrUnauthenticated) {
		t.Fatalf("agent key opened the API: %v", err)
	}
	_, apiToken, _ := e.svc.CreateUserWithToken(ctx, "alice@example.com", "test")
	if _, err := e.svc.AuthenticateAgent(ctx, apiToken); !errors.Is(err, service.ErrUnauthenticatedAgent) {
		t.Fatalf("API token opened the MCP endpoint: %v", err)
	}

	// Bob neither sees nor revokes Alice's key.
	if keys, _ := e.svc.ListAgentKeys(ctx, bob); len(keys) != 0 {
		t.Fatalf("bob sees %d of alice's keys", len(keys))
	}
	if err := e.svc.RevokeAgentKey(ctx, bob, row.ID); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("bob revoked alice's key: %v", err)
	}

	if err := e.svc.RevokeAgentKey(ctx, alice, row.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.AuthenticateAgent(ctx, key); !errors.Is(err, service.ErrUnauthenticatedAgent) {
		t.Fatalf("a revoked key still works: %v", err)
	}
	if err := e.svc.RevokeAgentKey(ctx, alice, row.ID); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("revoking twice: %v", err)
	}
}

func TestAgentKeyInputIsChecked(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	for _, tc := range []struct {
		name  string
		scope service.AgentScope
	}{
		{"", service.ScopeRead},
		{strings.Repeat("x", 61), service.ScopeRead},
		{"Muse", ""},
		{"Muse", "admin"},
	} {
		var br *service.BadRequest
		if _, _, err := e.svc.IssueAgentKey(ctx, alice, tc.name, tc.scope); !errors.As(err, &br) {
			t.Errorf("name %q scope %q: %v, want a bad request", tc.name, tc.scope, err)
		}
	}
}

func TestAgentScopesInclude(t *testing.T) {
	cases := []struct {
		have, need service.AgentScope
		want       bool
	}{
		{service.ScopeRead, service.ScopeRead, true},
		{service.ScopeRead, service.ScopeDraft, false},
		{service.ScopeRead, service.ScopePublish, false},
		{service.ScopeDraft, service.ScopeRead, true},
		{service.ScopeDraft, service.ScopePublish, false},
		{service.ScopePublish, service.ScopeDraft, true},
		{"", service.ScopeRead, false},
	}
	for _, c := range cases {
		if got := c.have.Allows(c.need); got != c.want {
			t.Errorf("%q allows %q = %v, want %v", c.have, c.need, got, c.want)
		}
	}
}

func TestCheckPostStoresNothing(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	in := service.CreatePostInput{Text: "hello", AccountIDs: []uuid.UUID{acct}}
	if err := e.svc.CheckPost(ctx, alice, in); err != nil {
		t.Fatal(err)
	}
	in.Text = strings.Repeat("a", 2001)
	var ve *service.ValidationError
	if err := e.svc.CheckPost(ctx, alice, in); !errors.As(err, &ve) || len(ve.Issues) == 0 {
		t.Fatalf("too long for Discord: %v", err)
	}
	var posts, jobs int
	_ = e.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM posts), (SELECT count(*) FROM river_job)`).Scan(&posts, &jobs)
	if posts != 0 || jobs != 0 {
		t.Fatalf("a check stored %d posts and %d jobs", posts, jobs)
	}
}
