// Package mcp lets an AI assistant use Postitheka over the Model Context
// Protocol (MCP-001): streamable HTTP at POST /v1/mcp, stateless, with an
// agent key (pst_mcp_) as the bearer token.
//
// Every tool is a thin call into internal/service, the same functions the
// HTTP API uses, so the product rules hold here unchanged: all or nothing at
// the door, every query scoped by user, never post twice. What a key may call
// is its scope, chosen when the key was made:
//
//	read     list_accounts, list_platforms, list_posts, get_post
//	draft    + check_post, create_draft (validates and returns a composer link; stores and sends nothing)
//	publish  + publish_post (CreatePost with a required idempotency key)
//
// There is no upload tool: a post can only use files already uploaded.
package mcp

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/FACorreiaa/postitheka/internal/ratelimit"
	"github.com/FACorreiaa/postitheka/internal/service"
)

// Path is where the endpoint is mounted, outside the OpenAPI spec: it speaks
// JSON-RPC, and its bearer is an agent key, not an API token.
const Path = "/v1/mcp"

const serverName = "postitheka"

// Version is what the handshake reports.
var Version = "dev"

// Deps is what the endpoint needs.
type Deps struct {
	Service *service.Service
	Log     *slog.Logger
	// PublicURL is the server's external base URL, without a trailing slash.
	// It is the one Origin a browser may call from, and the composer links
	// create_draft returns start with it.
	PublicURL string
	Limits    Limits
}

// Handler is the endpoint: origin guard, agent-key authentication and rate
// limits, then the MCP server for the key's scope.
//
// One server per scope, built once, rather than one server with every tool
// and a check inside each: tools/list then shows a key only what it may call,
// so an assistant holding a read key is never offered publish_post at all.
// Each tool still checks the scope itself (requireScope), in case a client
// calls a tool it was not shown.
func Handler(d Deps) http.Handler {
	if d.Log == nil {
		d.Log = slog.Default()
	}
	t := &tools{
		svc:       d.Service,
		publicURL: d.PublicURL,
		posts:     ratelimit.New(d.Limits.PostsPerMinute, time.Minute),
	}
	servers := map[service.AgentScope]*mcp.Server{}
	for _, scope := range []service.AgentScope{service.ScopeRead, service.ScopeDraft, service.ScopePublish} {
		servers[scope] = newServer(t, scope)
	}
	streamable := mcp.NewStreamableHTTPHandler(func(r *http.Request) *mcp.Server {
		// authenticate put a caller in the context, or the request never got
		// here. An unknown scope gets no server, which the SDK answers 400.
		caller, ok := callerFrom(r.Context())
		if !ok {
			return nil
		}
		return servers[caller.Scope]
	}, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true})

	return originGuard(d.PublicURL, newGuard(d).authenticate(streamable))
}

func newServer(t *tools, scope service.AgentScope) *mcp.Server {
	server := mcp.NewServer(&mcp.Implementation{Name: serverName, Version: Version}, &mcp.ServerOptions{
		Instructions: instructions(scope),
	})
	t.registerRead(server)
	if scope.Allows(service.ScopeDraft) {
		t.registerDraft(server)
	}
	if scope.Allows(service.ScopePublish) {
		t.registerPublish(server)
	}
	return server
}

func instructions(scope service.AgentScope) string {
	base := "Postitheka publishes one post to several of the user's connected accounts (Discord, LinkedIn, Threads, X, " +
		"Instagram, Facebook, TikTok). Account ids come from list_accounts; each platform's limits come from list_platforms. "
	switch scope {
	case service.ScopePublish:
		return base + "This key may publish. Only call publish_post when the user has asked for that exact post to go out now " +
			"or at a set time; otherwise use create_draft and let them press Publish. Reuse the same idempotency_key when retrying " +
			"one post, so it is never sent twice."
	case service.ScopeDraft:
		return base + "This key may check posts and prepare them, but not publish: create_draft returns a link that opens the " +
			"post in Postitheka's composer, where the user publishes it."
	default:
		return base + "This key may only read."
	}
}
