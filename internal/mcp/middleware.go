package mcp

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"math"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/FACorreiaa/postitheka/internal/httpapi"
	"github.com/FACorreiaa/postitheka/internal/ratelimit"
	"github.com/FACorreiaa/postitheka/internal/service"
)

// Limits are the endpoint's rate limits, each per minute (OPS-002's numbers
// where one applies). They are this endpoint's own buckets: an assistant and
// the person's own clients do not share an allowance.
type Limits struct {
	// FailedAuthPerMinute is per address and counts only refused keys, as
	// the API's UnauthenticatedPerMinute does.
	FailedAuthPerMinute int
	// RequestsPerMinute is per key: every JSON-RPC call, tools/list included.
	RequestsPerMinute int
	// PostsPerMinute is per user, for publish_post, matching the API's post
	// limit.
	PostsPerMinute int
}

// DefaultLimits are judgement, not measurement, like httpapi.DefaultLimits.
var DefaultLimits = Limits{
	FailedAuthPerMinute: httpapi.DefaultLimits.UnauthenticatedPerMinute,
	RequestsPerMinute:   120,
	PostsPerMinute:      httpapi.DefaultLimits.PostsPerMinute,
}

// realm names this server in the WWW-Authenticate header of every 401, which
// is how an MCP client learns that it needs a bearer token at all.
const wwwAuthenticate = `Bearer realm="postitheka"`

type guard struct {
	svc      *service.Service
	log      *slog.Logger
	failed   *ratelimit.Limiter
	requests *ratelimit.Limiter
}

func newGuard(d Deps) *guard {
	return &guard{
		svc:      d.Service,
		log:      d.Log,
		failed:   ratelimit.New(d.Limits.FailedAuthPerMinute, time.Minute),
		requests: ratelimit.New(d.Limits.RequestsPerMinute, time.Minute),
	}
}

type callerKey struct{}

func withCaller(ctx context.Context, c service.AgentCaller) context.Context {
	return context.WithValue(ctx, callerKey{}, c)
}

func callerFrom(ctx context.Context) (service.AgentCaller, bool) {
	c, ok := ctx.Value(callerKey{}).(service.AgentCaller)
	return c, ok
}

// authenticate resolves the agent key before the SDK reads the body, so a
// caller without one learns nothing about the server. Only agent keys pass:
// an API token (pk_) is refused like an unknown key, so a session token pasted
// into an assistant gets it nothing.
func (g *guard) authenticate(next http.Handler) http.Handler {
	refuse := func(w http.ResponseWriter, r *http.Request, msg string) {
		if ok, wait := g.failed.Allow(httpapi.ClientAddress(r)); !ok {
			writeTooMany(w, wait)
			return
		}
		w.Header().Set("WWW-Authenticate", wwwAuthenticate)
		writeError(w, http.StatusUnauthorized, msg)
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		key, ok := bearer(r)
		if !ok {
			refuse(w, r, "missing Authorization: Bearer pst_mcp_… header; create a key in Postitheka's settings")
			return
		}
		caller, err := g.svc.AuthenticateAgent(r.Context(), key)
		if errors.Is(err, service.ErrUnauthenticatedAgent) {
			refuse(w, r, "unknown or revoked agent key")
			return
		}
		if err != nil {
			g.log.Error("mcp authenticate", slog.Any("error", err))
			writeError(w, http.StatusInternalServerError, "internal error")
			return
		}
		if ok, wait := g.requests.Allow(caller.KeyID.String()); !ok {
			writeTooMany(w, wait)
			return
		}
		next.ServeHTTP(w, r.WithContext(withCaller(r.Context(), caller)))
	})
}

func bearer(r *http.Request) (string, bool) {
	const prefix = "Bearer "
	h := r.Header.Get("Authorization")
	if len(h) <= len(prefix) || !strings.EqualFold(h[:len(prefix)], prefix) {
		return "", false
	}
	key := strings.TrimSpace(h[len(prefix):])
	return key, key != ""
}

// originGuard refuses a browser page on another site. Assistants call from
// their own servers and send no Origin at all, so a request without one
// passes; one with an Origin passes only from Postitheka's own pages. The key
// is still required either way: this stops a page from riding a key, it does
// not replace one.
func originGuard(publicURL string, next http.Handler) http.Handler {
	own := ""
	if u, err := url.Parse(publicURL); err == nil && u.Scheme != "" && u.Host != "" {
		own = u.Scheme + "://" + u.Host
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if origin := r.Header.Get("Origin"); origin != "" && !strings.EqualFold(origin, own) {
			writeError(w, http.StatusForbidden, "requests from this origin are not allowed")
			return
		}
		next.ServeHTTP(w, r)
	})
}

func writeError(w http.ResponseWriter, status int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": msg})
}

func writeTooMany(w http.ResponseWriter, wait time.Duration) {
	w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(wait.Seconds()))))
	writeError(w, http.StatusTooManyRequests, "too many requests; wait and try again")
}
