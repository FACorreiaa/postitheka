package httpapi_test

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/FACorreiaa/postitheka/internal/database/testdb"
	"github.com/FACorreiaa/postitheka/internal/httpapi"
	"github.com/FACorreiaa/postitheka/internal/media"
	"github.com/FACorreiaa/postitheka/internal/service"
)

// bucket is storage that only empties prefixes, which is all deleting a user asks of it.
// failOn is the call, counted from 1, that fails; onDelete runs inside each call.
type bucket struct {
	calls    atomic.Int32
	failOn   int32
	onDelete func()
}

func (b *bucket) DeletePrefix(ctx context.Context, _ string) (int, error) {
	n := b.calls.Add(1)
	if b.onDelete != nil {
		b.onDelete()
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	if n == b.failOn {
		return 0, errors.New("storage is down")
	}
	return 0, nil
}

var errUnused = errors.New("unused")

func (*bucket) PresignUpload(context.Context, string, time.Duration) (string, error) {
	return "", errUnused
}

func (*bucket) Stat(context.Context, string) (media.Object, error)  { return media.Object{}, errUnused }
func (*bucket) Open(context.Context, string) (io.ReadCloser, error) { return nil, errUnused }
func (*bucket) Delete(context.Context, string) error                { return errUnused }
func (*bucket) PublicURL(context.Context, string, time.Duration) (string, error) {
	return "", errUnused
}

// deleteEnv is the API over a real database, with one user and their token.
func deleteEnv(t *testing.T, storage *bucket) (send func(ctx context.Context, token string) int, token string, users func() int) {
	t.Helper()
	pool := testdb.New(t)
	svc := service.New(service.Deps{Pool: pool, Storage: storage})
	r := chi.NewRouter()
	httpapi.Mount(r, svc, slog.New(slog.DiscardHandler), httpapi.DefaultLimits)

	_, token, err := svc.CreateUserWithToken(context.Background(), "alice@example.com", "test")
	if err != nil {
		t.Fatal(err)
	}
	send = func(ctx context.Context, token string) int {
		req := httptest.NewRequest(http.MethodDelete, "/v1/user", nil).WithContext(ctx)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec.Code
	}
	users = func() int {
		var n int
		if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM users`).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	return send, token, users
}

func TestDeleteUserEndsTheAccountAndItsToken(t *testing.T) {
	send, token, users := deleteEnv(t, &bucket{})
	ctx := context.Background()

	if code := send(ctx, ""); code != http.StatusUnauthorized {
		t.Fatalf("no token: status %d, want 401", code)
	}
	if n := users(); n != 1 {
		t.Fatalf("%d users after a refused call, want 1", n)
	}
	if code := send(ctx, token); code != http.StatusNoContent {
		t.Fatalf("status %d, want 204", code)
	}
	if n := users(); n != 0 {
		t.Fatalf("%d users left, want none", n)
	}
	if code := send(ctx, token); code != http.StatusUnauthorized {
		t.Fatalf("the deleted user's token: status %d, want 401", code)
	}
}

// Closing the tab cancels the request. Stopping there would leave the uploads gone and the
// posts that use them still in place.
func TestDeleteUserFinishesWhenTheCallerGoesAway(t *testing.T) {
	ctx, leave := context.WithCancel(context.Background())
	defer leave()
	send, token, users := deleteEnv(t, &bucket{onDelete: leave})

	send(ctx, token)
	if n := users(); n != 0 {
		t.Fatalf("%d users left after the caller went away, want none", n)
	}
}

func TestDeleteUserWithStorageDownKeepsTheUser(t *testing.T) {
	send, token, users := deleteEnv(t, &bucket{failOn: 1})
	ctx := context.Background()

	if code := send(ctx, token); code != http.StatusInternalServerError {
		t.Fatalf("status %d, want 500", code)
	}
	if n := users(); n != 1 {
		t.Fatalf("%d users, want the user kept so the call can be made again", n)
	}
	if code := send(ctx, token); code != http.StatusNoContent {
		t.Fatalf("second try: status %d, want 204", code)
	}
}

// The second sweep of the bucket runs after the row is gone. The person's account is deleted by
// then, so "try again" would be wrong: their token no longer works.
func TestDeleteUserAnswersDeletedWhenOnlyTheLastSweepFails(t *testing.T) {
	send, token, users := deleteEnv(t, &bucket{failOn: 2})

	if code := send(context.Background(), token); code != http.StatusNoContent {
		t.Fatalf("status %d, want 204", code)
	}
	if n := users(); n != 0 {
		t.Fatalf("%d users left, want none", n)
	}
}
