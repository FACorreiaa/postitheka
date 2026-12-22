package httpapi_test

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"

	"github.com/FACorreiaa/postitheka/internal/database/testdb"
	"github.com/FACorreiaa/postitheka/internal/httpapi"
	"github.com/FACorreiaa/postitheka/internal/service"
)

// BRAND-002 over the wire: the fields and the query reach the service and come
// back. What they mean is tested in internal/service.
func TestBrandsOverTheAPI(t *testing.T) {
	ctx := context.Background()
	pool := testdb.New(t)
	svc := service.New(service.Deps{Pool: pool, Storage: &bucket{}})
	r := chi.NewRouter()
	httpapi.Mount(r, svc, slog.New(slog.DiscardHandler), httpapi.DefaultLimits)
	alice, token, err := svc.CreateUserWithToken(ctx, "alice@example.com", "test")
	if err != nil {
		t.Fatal(err)
	}
	_, bobToken, err := svc.CreateUserWithToken(ctx, "bob@example.com", "test")
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		`INSERT INTO accounts (id, user_id, platform, display_name, credentials, brand) VALUES (gen_random_uuid(), $1, 'discord', 'general', '', 'R&D / misc')`,
		`INSERT INTO brands (user_id, name) VALUES ($1, 'R&D / misc')`,
		`INSERT INTO posts (user_id, text, scheduled_at, brand) VALUES ($1, 'filed', now(), 'R&D / misc')`,
		`INSERT INTO posts (user_id, text, scheduled_at) VALUES ($1, 'loose', now())`,
	} {
		if _, err := pool.Exec(ctx, q, alice); err != nil {
			t.Fatal(err)
		}
	}
	send := func(token, method, path, body string, into any) int {
		t.Helper()
		var b io.Reader
		if body != "" {
			b = strings.NewReader(body)
		}
		req := httptest.NewRequest(method, path, b)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		if into != nil && rec.Code == http.StatusOK {
			if err := json.Unmarshal(rec.Body.Bytes(), into); err != nil {
				t.Fatalf("%s %s: %v in %s", method, path, err, rec.Body)
			}
		}
		return rec.Code
	}

	var brands []httpapi.Brand
	if code := send(token, "GET", "/v1/brands", "", &brands); code != 200 || len(brands) != 1 || brands[0].Name != "R&D / misc" {
		t.Fatalf("list: %d %+v", code, brands)
	}
	path := "/v1/brands/" + brands[0].Id.String()
	var saved httpapi.Brand
	if code := send(token, "PATCH", path, `{"default_first_comment":"#rnd"}`, &saved); code != 200 || saved.DefaultFirstComment == nil || *saved.DefaultFirstComment != "#rnd" {
		t.Fatalf("set the default: %d %+v", code, saved)
	}
	if code := send(bobToken, "PATCH", path, `{"default_first_comment":"mine"}`, nil); code != 404 {
		t.Fatalf("another user's brand: %d, want 404", code)
	}
	long, _ := json.Marshal(map[string]string{"default_first_comment": strings.Repeat("a", service.MaxDefaultCommentLength+1)})
	if code := send(token, "PATCH", path, string(long), nil); code != 400 {
		t.Fatalf("too long: %d, want 400", code)
	}

	var posts []httpapi.Post
	if code := send(token, "GET", "/v1/posts?brand="+url.QueryEscape("R&D / misc"), "", &posts); code != 200 || len(posts) != 1 || posts[0].Brand == nil || *posts[0].Brand != "R&D / misc" {
		t.Fatalf("the brand's posts: %d %+v", code, posts)
	}
	if code := send(token, "GET", "/v1/posts", "", &posts); code != 200 || len(posts) != 2 {
		t.Fatalf("every post: %d %+v", code, posts)
	}
	if code := send(token, "POST", "/v1/posts", `{"text":"hi","account_ids":["`+alice.String()+`"],"brand":"Loci"}`, nil); code != 422 {
		t.Fatalf("a brand that is none: %d, want 422", code)
	}
}
