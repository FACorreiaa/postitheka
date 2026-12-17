package mcp_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/google/uuid"
	"github.com/riverqueue/river"
	"github.com/riverqueue/river/riverdriver/riverpgxv5"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/FACorreiaa/postitheka/internal/database/testdb"
	"github.com/FACorreiaa/postitheka/internal/jobs"
	"github.com/FACorreiaa/postitheka/internal/mcp"
	"github.com/FACorreiaa/postitheka/internal/publisher"
	"github.com/FACorreiaa/postitheka/internal/publisher/discord"
	"github.com/FACorreiaa/postitheka/internal/secretbox"
	"github.com/FACorreiaa/postitheka/internal/service"
)

const publicURL = "https://postitheka.test"

// discordStub answers the webhook check and counts every message sent. No
// test here may send one: the River client is never started, so a publish
// only queues a job.
type discordStub struct{ posts atomic.Int32 }

func (d *discordStub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		_, _ = io.WriteString(w, `{"id":"42","name":"general","guild_id":"g","channel_id":"c"}`)
		return
	}
	d.posts.Add(1)
	w.WriteHeader(http.StatusInternalServerError)
}

type env struct {
	pool    *pgxpool.Pool
	svc     *service.Service
	url     string
	discord *discordStub
}

func setup(t *testing.T) *env {
	t.Helper()
	pool := testdb.New(t)

	stub := &discordStub{}
	srv := httptest.NewServer(stub)
	t.Cleanup(srv.Close)
	target, _ := url.Parse(srv.URL)
	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		r = r.Clone(r.Context())
		r.URL.Scheme, r.URL.Host = target.Scheme, target.Host
		return http.DefaultTransport.RoundTrip(r)
	})}

	box, err := secretbox.New(bytes.Repeat([]byte{7}, secretbox.KeySize))
	if err != nil {
		t.Fatal(err)
	}
	discordPub := discord.New(client)
	// Registered so a publish can queue its job, and never started, so no job
	// runs: nothing here reaches a platform.
	workers := river.NewWorkers()
	river.AddWorker(workers, &neverWorks{})
	rc, err := river.NewClient(riverpgxv5.New(pool), &river.Config{Workers: workers})
	if err != nil {
		t.Fatal(err)
	}
	svc := service.New(service.Deps{
		Pool: pool, River: rc, Box: box, Registry: publisher.NewRegistry(discordPub), Discord: discordPub, PublicURL: publicURL,
	})
	api := httptest.NewServer(mcp.Handler(mcp.Deps{
		Service: svc, Log: slog.New(slog.DiscardHandler), PublicURL: publicURL, Limits: mcp.DefaultLimits,
	}))
	t.Cleanup(api.Close)
	return &env{pool: pool, svc: svc, url: api.URL, discord: stub}
}

type neverWorks struct {
	river.WorkerDefaults[jobs.PublishArgs]
}

func (*neverWorks) Work(context.Context, *river.Job[jobs.PublishArgs]) error {
	return errors.New("no job runs in these tests")
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func (e *env) user(t *testing.T, email string) uuid.UUID {
	t.Helper()
	id, _, err := e.svc.CreateUserWithToken(context.Background(), email, "test")
	if err != nil {
		t.Fatal(err)
	}
	return id
}

func (e *env) account(t *testing.T, userID uuid.UUID) uuid.UUID {
	t.Helper()
	acct, err := e.svc.ConnectDiscord(context.Background(), userID, "https://discord.com/api/webhooks/42/secret-token", nil)
	if err != nil {
		t.Fatal(err)
	}
	return acct.ID
}

func (e *env) key(t *testing.T, userID uuid.UUID, scope service.AgentScope) string {
	t.Helper()
	key, _, err := e.svc.IssueAgentKey(context.Background(), userID, "Muse", scope)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

type rpcResponse struct {
	status int
	header http.Header
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Message string `json:"message"`
	} `json:"error"`
}

// call sends one JSON-RPC request the way a remote MCP client does, with no
// session: the endpoint is stateless.
func (e *env) call(t *testing.T, auth, origin, method string, params any) rpcResponse {
	t.Helper()
	body, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": 1, "method": method, "params": params})
	req, _ := http.NewRequest(http.MethodPost, e.url, bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	if auth != "" {
		req.Header.Set("Authorization", auth)
	}
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	out := rpcResponse{status: resp.StatusCode, header: resp.Header}
	if resp.StatusCode == http.StatusOK {
		if err := json.Unmarshal(raw, &out); err != nil {
			t.Fatalf("%s: %v in %s", method, err, raw)
		}
	}
	return out
}

func initialize() map[string]any {
	return map[string]any{
		"protocolVersion": "2025-06-18",
		"capabilities":    map[string]any{},
		"clientInfo":      map[string]any{"name": "test", "version": "1"},
	}
}

func (e *env) toolNames(t *testing.T, key string) []string {
	t.Helper()
	resp := e.call(t, "Bearer "+key, "", "tools/list", map[string]any{})
	if resp.status != http.StatusOK || resp.Error != nil {
		t.Fatalf("tools/list: %d %+v", resp.status, resp.Error)
	}
	var list struct {
		Tools []struct {
			Name string `json:"name"`
		} `json:"tools"`
	}
	_ = json.Unmarshal(resp.Result, &list)
	var names []string
	for _, tool := range list.Tools {
		names = append(names, tool.Name)
	}
	slices.Sort(names)
	return names
}

type toolResult struct {
	IsError           bool            `json:"isError"`
	StructuredContent json.RawMessage `json:"structuredContent"`
	Content           []struct {
		Text string `json:"text"`
	} `json:"content"`
}

func (e *env) tool(t *testing.T, key, name string, args any) toolResult {
	t.Helper()
	resp := e.call(t, "Bearer "+key, "", "tools/call", map[string]any{"name": name, "arguments": args})
	if resp.status != http.StatusOK {
		t.Fatalf("%s: status %d", name, resp.status)
	}
	var out toolResult
	if resp.Error != nil {
		// Unknown tool: a protocol error rather than a tool error.
		return toolResult{IsError: true, Content: []struct {
			Text string `json:"text"`
		}{{Text: resp.Error.Message}}}
	}
	if err := json.Unmarshal(resp.Result, &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func (r toolResult) text() string {
	var b strings.Builder
	for _, c := range r.Content {
		b.WriteString(c.Text)
	}
	return b.String()
}

func TestRefusedKeysGet401WithTheRealm(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	revoked, row, _ := e.svc.IssueAgentKey(ctx, alice, "old", service.ScopeRead)
	if err := e.svc.RevokeAgentKey(ctx, alice, row.ID); err != nil {
		t.Fatal(err)
	}
	_, apiToken, _ := e.svc.CreateUserWithToken(ctx, "alice@example.com", "test")

	for name, auth := range map[string]string{
		"missing":      "",
		"not bearer":   "Basic " + base64.StdEncoding.EncodeToString([]byte("a:b")),
		"empty":        "Bearer ",
		"revoked":      "Bearer " + revoked,
		"unknown":      "Bearer " + service.AgentKeyPrefix + "nope",
		"wrong prefix": "Bearer lv_" + strings.TrimPrefix(e.key(t, alice, service.ScopeRead), service.AgentKeyPrefix),
		"api token":    "Bearer " + apiToken,
	} {
		resp := e.call(t, auth, "", "initialize", initialize())
		if resp.status != http.StatusUnauthorized {
			t.Errorf("%s: status %d, want 401", name, resp.status)
		}
		if got := resp.header.Get("WWW-Authenticate"); got != `Bearer realm="postitheka"` {
			t.Errorf("%s: WWW-Authenticate %q", name, got)
		}
	}
}

func TestInitializeWorksWithoutAnOrigin(t *testing.T) {
	e := setup(t)
	key := e.key(t, e.user(t, "alice@example.com"), service.ScopeRead)

	resp := e.call(t, "Bearer "+key, "", "initialize", initialize())
	if resp.status != http.StatusOK || resp.Error != nil {
		t.Fatalf("initialize: %d %+v", resp.status, resp.Error)
	}
	var init struct {
		ServerInfo struct {
			Name string `json:"name"`
		} `json:"serverInfo"`
	}
	_ = json.Unmarshal(resp.Result, &init)
	if init.ServerInfo.Name != "postitheka" {
		t.Fatalf("server %q", init.ServerInfo.Name)
	}

	if resp := e.call(t, "Bearer "+key, "https://evil.example", "initialize", initialize()); resp.status != http.StatusForbidden {
		t.Fatalf("another site's page: %d, want 403", resp.status)
	}
	if resp := e.call(t, "Bearer "+key, publicURL, "initialize", initialize()); resp.status != http.StatusOK {
		t.Fatalf("Postitheka's own page: %d", resp.status)
	}
}

func TestToolsFollowTheKeysScope(t *testing.T) {
	e := setup(t)
	alice := e.user(t, "alice@example.com")
	read := []string{"get_post", "list_accounts", "list_platforms", "list_posts"}
	draft := append(slices.Clone(read), "check_post", "create_draft")
	publish := append(slices.Clone(draft), "publish_post")
	for _, want := range [][]string{read, draft, publish} {
		slices.Sort(want)
	}

	readKey := e.key(t, alice, service.ScopeRead)
	if got := e.toolNames(t, readKey); !slices.Equal(got, read) {
		t.Errorf("read key sees %v, want %v", got, read)
	}
	if got := e.toolNames(t, e.key(t, alice, service.ScopeDraft)); !slices.Equal(got, draft) {
		t.Errorf("draft key sees %v, want %v", got, draft)
	}
	if got := e.toolNames(t, e.key(t, alice, service.ScopePublish)); !slices.Equal(got, publish) {
		t.Errorf("publish key sees %v, want %v", got, publish)
	}

	// Hidden is not enough: calling a tool the key was not shown must fail.
	acct := e.account(t, alice)
	for _, name := range []string{"publish_post", "create_draft", "check_post"} {
		res := e.tool(t, readKey, name, map[string]any{"text": "hi", "account_ids": []string{acct.String()}, "idempotency_key": "k"})
		if !res.IsError {
			t.Errorf("read key called %s: %s", name, res.text())
		}
	}
	var posts int
	_ = e.pool.QueryRow(context.Background(), "SELECT count(*) FROM posts").Scan(&posts)
	if posts != 0 || e.discord.posts.Load() != 0 {
		t.Fatalf("a read key stored %d posts and sent %d", posts, e.discord.posts.Load())
	}
}

func TestAKeySeesOnlyItsOwnersData(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	bobAcct := e.account(t, bob)
	bobPost, err := e.svc.CreatePost(ctx, bob, service.CreatePostInput{Text: "bob's", AccountIDs: []uuid.UUID{bobAcct}})
	if err != nil {
		t.Fatal(err)
	}
	aliceKey := e.key(t, alice, service.ScopePublish)

	var accounts struct {
		Accounts []any `json:"accounts"`
	}
	_ = json.Unmarshal(e.tool(t, aliceKey, "list_accounts", map[string]any{}).StructuredContent, &accounts)
	var posts struct {
		Posts []any `json:"posts"`
	}
	_ = json.Unmarshal(e.tool(t, aliceKey, "list_posts", map[string]any{}).StructuredContent, &posts)
	if len(accounts.Accounts) != 0 || len(posts.Posts) != 0 {
		t.Fatalf("alice's key sees %d accounts and %d posts of bob's", len(accounts.Accounts), len(posts.Posts))
	}
	if res := e.tool(t, aliceKey, "get_post", map[string]any{"post_id": bobPost.Post.ID.String()}); !res.IsError || !strings.Contains(res.text(), "no such post") {
		t.Fatalf("alice's key read bob's post: %s", res.text())
	}
	// Nor can it post to Bob's account.
	res := e.tool(t, aliceKey, "publish_post", map[string]any{"text": "hi", "account_ids": []string{bobAcct.String()}, "idempotency_key": "x"})
	if !res.IsError || !strings.Contains(res.text(), "do not exist") {
		t.Fatalf("alice's key posted to bob's account: %s", res.text())
	}
}

func TestCheckAndDraftStoreNothing(t *testing.T) {
	e := setup(t)
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	key := e.key(t, alice, service.ScopeDraft)
	post := map[string]any{"text": "hello", "first_comment": "#postitheka", "account_ids": []string{acct.String()}}

	var check struct {
		OK bool `json:"ok"`
	}
	_ = json.Unmarshal(e.tool(t, key, "check_post", post).StructuredContent, &check)
	if !check.OK {
		t.Fatal("check_post refused a post Discord takes")
	}
	tooLong := map[string]any{"text": strings.Repeat("a", 2001), "account_ids": []string{acct.String()}}
	res := e.tool(t, key, "check_post", tooLong)
	_ = json.Unmarshal(res.StructuredContent, &check)
	if res.IsError || check.OK || !strings.Contains(res.text(), "discord") {
		t.Fatalf("check_post on a post too long for Discord: %s", res.text())
	}
	if res := e.tool(t, key, "create_draft", tooLong); !res.IsError || !strings.Contains(res.text(), "nothing was stored or sent") {
		t.Fatalf("create_draft on a post too long: %s", res.text())
	}

	res = e.tool(t, key, "create_draft", post)
	var draft struct {
		ComposerURL string `json:"composer_url"`
	}
	_ = json.Unmarshal(res.StructuredContent, &draft)
	encoded, ok := strings.CutPrefix(draft.ComposerURL, publicURL+"/#draft=")
	if res.IsError || !ok {
		t.Fatalf("create_draft: %s", res.text())
	}
	raw, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil || !strings.Contains(string(raw), `"text":"hello"`) || !strings.Contains(string(raw), acct.String()) {
		t.Fatalf("composer link carries %s (%v)", raw, err)
	}

	var posts, jobs int
	_ = e.pool.QueryRow(context.Background(), "SELECT (SELECT count(*) FROM posts), (SELECT count(*) FROM river_job)").Scan(&posts, &jobs)
	if posts != 0 || jobs != 0 || e.discord.posts.Load() != 0 {
		t.Fatalf("a draft key stored %d posts, queued %d jobs, sent %d", posts, jobs, e.discord.posts.Load())
	}
}

func TestPublishPostIsIdempotent(t *testing.T) {
	e := setup(t)
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	key := e.key(t, alice, service.ScopePublish)
	args := map[string]any{"text": "once", "account_ids": []string{acct.String()}, "idempotency_key": "muse-1"}

	if res := e.tool(t, key, "publish_post", map[string]any{"text": "once", "account_ids": []string{acct.String()}}); !res.IsError {
		t.Fatalf("publish_post without an idempotency key: %s", res.text())
	}

	var ids []string
	for range 2 {
		res := e.tool(t, key, "publish_post", args)
		var post struct {
			ID      string `json:"id"`
			Targets []struct {
				Status string `json:"status"`
			} `json:"targets"`
		}
		_ = json.Unmarshal(res.StructuredContent, &post)
		if res.IsError || len(post.Targets) != 1 || post.Targets[0].Status != "pending" {
			t.Fatalf("publish_post: %s", res.text())
		}
		ids = append(ids, post.ID)
	}
	if ids[0] != ids[1] {
		t.Fatalf("a retry with the same key made a second post: %v", ids)
	}
	var posts, jobs int
	_ = e.pool.QueryRow(context.Background(), "SELECT (SELECT count(*) FROM posts), (SELECT count(*) FROM river_job WHERE kind = 'publish_target')").Scan(&posts, &jobs)
	if posts != 1 || jobs != 1 {
		t.Fatalf("%d posts and %d publish jobs, want 1 and 1", posts, jobs)
	}

	// The same key for a different post is refused, not answered with the first.
	args["text"] = "something else"
	if res := e.tool(t, key, "publish_post", args); !res.IsError || !strings.Contains(res.text(), "different post") {
		t.Fatalf("key reused for another post: %s", res.text())
	}
	if e.discord.posts.Load() != 0 {
		t.Fatal("a test sent a message to Discord")
	}
}
