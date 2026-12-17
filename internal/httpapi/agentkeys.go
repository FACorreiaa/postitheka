package httpapi

import (
	"context"
	"errors"

	"github.com/FACorreiaa/postitheka/internal/service"
)

// Keys for AI assistants on /v1/mcp (MCP-001). Managing them takes an API
// token like every spec route; an agent key cannot mint or revoke keys.

func (s *Server) ListAgentKeys(ctx context.Context, _ ListAgentKeysRequestObject) (ListAgentKeysResponseObject, error) {
	rows, err := s.svc.ListAgentKeys(ctx, userID(ctx))
	if err != nil {
		return nil, err
	}
	out := ListAgentKeys200JSONResponse{}
	for _, k := range rows {
		out = append(out, toAgentKey(k))
	}
	return out, nil
}

func (s *Server) CreateAgentKey(ctx context.Context, req CreateAgentKeyRequestObject) (CreateAgentKeyResponseObject, error) {
	key, row, err := s.svc.IssueAgentKey(ctx, userID(ctx), req.Body.Name, service.AgentScope(req.Body.Scope))
	if msg, ok := badRequest(err); ok {
		return CreateAgentKey400JSONResponse{BadRequestJSONResponse{Message: msg}}, nil
	}
	if err != nil {
		return nil, err
	}
	return CreateAgentKey201JSONResponse{Key: key, AgentKey: toAgentKey(row)}, nil
}

func (s *Server) RevokeAgentKey(ctx context.Context, req RevokeAgentKeyRequestObject) (RevokeAgentKeyResponseObject, error) {
	err := s.svc.RevokeAgentKey(ctx, userID(ctx), req.AgentKeyId)
	if errors.Is(err, service.ErrNotFound) {
		return RevokeAgentKey404JSONResponse{NotFoundJSONResponse{Message: "no such key, or it is already revoked"}}, nil
	}
	if err != nil {
		return nil, err
	}
	return RevokeAgentKey204Response{}, nil
}

func toAgentKey(k service.AgentKey) AgentKey {
	out := AgentKey{
		Id:            k.ID,
		Name:          k.Name,
		DisplayPrefix: k.DisplayPrefix,
		Scope:         AgentKeyScope(k.Scope),
		CreatedAt:     k.CreatedAt,
	}
	if k.LastUsedAt.Valid {
		out.LastUsedAt = &k.LastUsedAt.Time
	}
	if k.RevokedAt.Valid {
		out.RevokedAt = &k.RevokedAt.Time
	}
	return out
}
