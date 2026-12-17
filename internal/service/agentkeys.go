package service

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/FACorreiaa/postitheka/internal/db"
)

// AgentKeyPrefix starts every key an AI assistant uses on /v1/mcp (MCP-001).
// Different from tokenPrefix on purpose: each kind of credential is refused
// by the other's door before any lookup, so an agent key can never be used as
// a whole API session, and a leaked one is recognisable as what it is.
const AgentKeyPrefix = "pst_mcp_"

const (
	agentKeyBytes   = 32
	agentKeyShown   = len(AgentKeyPrefix) + 6
	maxAgentKeyName = 60
)

// AgentScope is the most a key may do. Each one includes the one before it.
type AgentScope string

const (
	ScopeRead    AgentScope = "read"
	ScopeDraft   AgentScope = "draft"
	ScopePublish AgentScope = "publish"
)

func (s AgentScope) Valid() bool {
	return s == ScopeRead || s == ScopeDraft || s == ScopePublish
}

// Allows reports whether a key of scope s may do what needs scope need.
func (s AgentScope) Allows(need AgentScope) bool {
	rank := map[AgentScope]int{ScopeRead: 1, ScopeDraft: 2, ScopePublish: 3}
	return rank[s] > 0 && rank[s] >= rank[need]
}

// AgentKey is a key as its owner sees it: never the key itself.
type AgentKey = db.AgentKey

// AgentCaller is who an agent key speaks for, and how far it may go.
type AgentCaller struct {
	KeyID  uuid.UUID
	UserID uuid.UUID
	Scope  AgentScope
}

// ErrUnauthenticatedAgent is a key that is missing, unknown, revoked, or not
// an agent key at all.
var ErrUnauthenticatedAgent = errors.New("unauthenticated agent key")

// IssueAgentKey makes a key for userID. The key is returned once; only its
// SHA-256 is stored, with its first few characters for the person to tell
// keys apart. The scope is exactly what the caller asked for: nothing here
// raises it, and nothing defaults it to publish.
func (s *Service) IssueAgentKey(ctx context.Context, userID uuid.UUID, name string, scope AgentScope) (string, AgentKey, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > maxAgentKeyName {
		return "", AgentKey{}, &BadRequest{Message: fmt.Sprintf("name must be 1 to %d characters", maxAgentKeyName)}
	}
	if !scope.Valid() {
		return "", AgentKey{}, &BadRequest{Message: "scope must be read, draft or publish"}
	}
	secret := make([]byte, agentKeyBytes)
	_, _ = rand.Read(secret)
	key := AgentKeyPrefix + base64.RawURLEncoding.EncodeToString(secret)
	row, err := s.q.CreateAgentKey(ctx, db.CreateAgentKeyParams{
		UserID:        userID,
		Name:          name,
		DisplayPrefix: key[:agentKeyShown],
		KeyHash:       hashToken(key),
		Scope:         string(scope),
	})
	if err != nil {
		return "", AgentKey{}, fmt.Errorf("agent key: %w", err)
	}
	return key, row, nil
}

// ListAgentKeys is the user's keys, newest first, revoked ones included.
func (s *Service) ListAgentKeys(ctx context.Context, userID uuid.UUID) ([]AgentKey, error) {
	return s.q.ListAgentKeys(ctx, userID)
}

// RevokeAgentKey turns a key off. The next request made with it is refused.
// A key that is not the user's, or is already revoked, is ErrNotFound.
func (s *Service) RevokeAgentKey(ctx context.Context, userID, keyID uuid.UUID) error {
	n, err := s.q.RevokeAgentKey(ctx, db.RevokeAgentKeyParams{ID: keyID, UserID: userID})
	if err != nil {
		return fmt.Errorf("revoke agent key: %w", err)
	}
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

// AuthenticateAgent resolves an agent key and records that it was used, in one
// statement. The lookup is by hash, as Authenticate's is. An API token (pk_)
// is refused here before any lookup.
func (s *Service) AuthenticateAgent(ctx context.Context, key string) (AgentCaller, error) {
	if !strings.HasPrefix(key, AgentKeyPrefix) {
		return AgentCaller{}, ErrUnauthenticatedAgent
	}
	row, err := s.q.UseAgentKey(ctx, hashToken(key))
	if errors.Is(err, pgx.ErrNoRows) {
		return AgentCaller{}, ErrUnauthenticatedAgent
	}
	if err != nil {
		return AgentCaller{}, fmt.Errorf("authenticate agent: %w", err)
	}
	return AgentCaller{KeyID: row.ID, UserID: row.UserID, Scope: AgentScope(row.Scope)}, nil
}
