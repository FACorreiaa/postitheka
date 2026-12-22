package service_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"mime"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
	"github.com/riverqueue/river/riverdriver/riverpgxv5"
	"github.com/riverqueue/river/rivertype"

	"github.com/FACorreiaa/postitheka/internal/analytics"
	"github.com/FACorreiaa/postitheka/internal/database/testdb"
	"github.com/FACorreiaa/postitheka/internal/db"
	"github.com/FACorreiaa/postitheka/internal/jobs"
	"github.com/FACorreiaa/postitheka/internal/media"
	"github.com/FACorreiaa/postitheka/internal/publisher"
	"github.com/FACorreiaa/postitheka/internal/publisher/discord"
	"github.com/FACorreiaa/postitheka/internal/secretbox"
	"github.com/FACorreiaa/postitheka/internal/service"
)

const webhookURL = "https://discord.com/api/webhooks/42/secret-token"

// fakeStorage is object storage held in memory. put stands in for the
// client's PUT to the presigned URL.
type fakeStorage struct {
	mu          sync.Mutex
	failDeletes bool
	objects     map[string]fakeObject
}

type fakeObject struct {
	contentType string
	data        []byte
}

func (f *fakeStorage) put(key, contentType string, data []byte) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.objects[key] = fakeObject{contentType, data}
}

func (f *fakeStorage) PresignUpload(_ context.Context, key string, _ time.Duration) (string, error) {
	return "https://storage.test/" + key + "?signed", nil
}

func (f *fakeStorage) Stat(_ context.Context, key string) (media.Object, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	o, ok := f.objects[key]
	if !ok {
		return media.Object{}, media.ErrNotFound
	}
	return media.Object{Size: int64(len(o.data)), ContentType: o.contentType}, nil
}

func (f *fakeStorage) Open(_ context.Context, key string) (io.ReadCloser, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	o, ok := f.objects[key]
	if !ok {
		return nil, media.ErrNotFound
	}
	return io.NopCloser(bytes.NewReader(o.data)), nil
}

func (f *fakeStorage) Delete(_ context.Context, key string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.objects, key)
	return nil
}

func (f *fakeStorage) DeletePrefix(_ context.Context, prefix string) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.failDeletes {
		return 0, errors.New("storage is down")
	}
	n := 0
	for key := range f.objects {
		if strings.HasPrefix(key, prefix) {
			delete(f.objects, key)
			n++
		}
	}
	return n, nil
}

func (f *fakeStorage) has(key string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	_, ok := f.objects[key]
	return ok
}

func (f *fakeStorage) PublicURL(context.Context, string, time.Duration) (string, error) {
	return "", errors.New("unused")
}

// discordStub answers as Discord would. postStatus decides how the next
// message is received; files records what arrived.
type discordStub struct {
	postStatus atomic.Int32
	posts      atomic.Int32
	mu         sync.Mutex
	files      []string
	// forum makes the stub a forum channel: a message without a thread
	// name is refused, and the names that arrive are recorded.
	forum       atomic.Bool
	threadNames []string
}

func (d *discordStub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		_, _ = io.WriteString(w, `{"id":"42","name":"general","guild_id":"g","channel_id":"c"}`)
		return
	}
	d.posts.Add(1)
	if mt, params, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); mt == "multipart/form-data" {
		mr := multipart.NewReader(r.Body, params["boundary"])
		for {
			part, err := mr.NextPart()
			if err != nil {
				break
			}
			data, _ := io.ReadAll(part)
			if part.FileName() != "" {
				d.mu.Lock()
				d.files = append(d.files, string(data))
				d.mu.Unlock()
			}
		}
	} else if d.forum.Load() {
		var pl struct {
			ThreadName string `json:"thread_name"`
		}
		_ = json.NewDecoder(r.Body).Decode(&pl)
		if pl.ThreadName == "" {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, `{"message":"Webhooks posted to forum channels must have a thread_name or thread_id","code":220001}`)
			return
		}
		d.mu.Lock()
		d.threadNames = append(d.threadNames, pl.ThreadName)
		d.mu.Unlock()
	}
	status := int(d.postStatus.Load())
	w.WriteHeader(status)
	if status == http.StatusOK {
		_, _ = io.WriteString(w, `{"id":"m1","channel_id":"c"}`)
	} else {
		_, _ = io.WriteString(w, `{"message":"stub failure"}`)
	}
}

type env struct {
	pool    *pgxpool.Pool
	q       *db.Queries
	svc     *service.Service
	worker  *jobs.PublishWorker
	comment *jobs.CommentWorker
	workers *river.Workers
	storage *fakeStorage
	discord *discordStub
	events  *recordedEvents
	box     *secretbox.Box
}

// recordedEvents is an analytics client that keeps what it is given.
type recordedEvents struct {
	mu     sync.Mutex
	events []analytics.Event
}

func (r *recordedEvents) Capture(e analytics.Event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.events = append(r.events, e)
}

func (r *recordedEvents) Close(context.Context) error { return nil }

// names lists events as "name" or "name:reason", in order.
func (r *recordedEvents) names() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := []string{}
	for _, e := range r.events {
		n := e.Name
		if reason, ok := e.Props["reason"]; ok {
			n += ":" + reason.(string)
		}
		out = append(out, n)
	}
	return out
}

func (r *recordedEvents) reset() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.events = nil
}

// extra publishers are registered beside Discord, for tests of flows that
// need a platform of another kind.
func setup(t *testing.T, extra ...publisher.Publisher) *env {
	t.Helper()
	pool := testdb.New(t)

	stub := &discordStub{}
	stub.postStatus.Store(http.StatusOK)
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
	registry := publisher.NewRegistry(append([]publisher.Publisher{discordPub}, extra...)...)
	storage := &fakeStorage{objects: map[string]fakeObject{}}
	q := db.New(pool)

	events := &recordedEvents{}
	worker := jobs.NewPublishWorker(pool, box, registry, storage, events, slog.New(slog.DiscardHandler))
	comment := jobs.NewCommentWorker(worker)
	workers := river.NewWorkers()
	river.AddWorker(workers, worker)
	river.AddWorker(workers, comment)

	// Not started: tests that want jobs worked start their own client, and
	// the rest call the worker directly so each outcome is deterministic.
	rc, err := river.NewClient(riverpgxv5.New(pool), &river.Config{Workers: workers})
	if err != nil {
		t.Fatal(err)
	}
	// Work called directly has no River client in its context to queue a
	// comment with.
	worker.Inserter = rc

	svc := service.New(service.Deps{
		Pool: pool, River: rc, Box: box, Registry: registry, Storage: storage, Discord: discordPub, Analytics: events,
		PublicURL: "https://postitheka.test",
	})
	return &env{pool: pool, q: q, svc: svc, worker: worker, comment: comment, workers: workers, storage: storage, discord: stub, events: events, box: box}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func (e *env) user(t *testing.T, email string) uuid.UUID {
	t.Helper()
	id, token, err := e.svc.CreateUserWithToken(context.Background(), email, "test")
	if err != nil {
		t.Fatal(err)
	}
	got, err := e.svc.Authenticate(context.Background(), token)
	if err != nil || got != id {
		t.Fatalf("token does not authenticate its own user: %v", err)
	}
	return id
}

func (e *env) account(t *testing.T, userID uuid.UUID) uuid.UUID {
	t.Helper()
	acct, err := e.svc.ConnectDiscord(context.Background(), userID, webhookURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	return acct.ID
}

// upload reserves an upload and completes it the way a client would.
func (e *env) upload(t *testing.T, userID uuid.UUID, contentType string, data []byte) uuid.UUID {
	t.Helper()
	up, err := e.svc.ReserveUpload(context.Background(), userID, contentType, int64(len(data)), service.VideoFacts{})
	if err != nil {
		t.Fatal(err)
	}
	key := strings.TrimSuffix(strings.TrimPrefix(up.URL, "https://storage.test/"), "?signed")
	e.storage.put(key, contentType, data)
	return up.MediaID
}

func (e *env) runJob(t *testing.T, targetID uuid.UUID, attempt int) error {
	t.Helper()
	return e.worker.Work(context.Background(), &river.Job[jobs.PublishArgs]{
		JobRow: &rivertype.JobRow{Attempt: attempt, MaxAttempts: 10},
		Args:   jobs.PublishArgs{TargetID: targetID},
	})
}

func (e *env) target(t *testing.T, userID, postID uuid.UUID) db.PostTarget {
	t.Helper()
	view, err := e.svc.GetPost(context.Background(), userID, postID)
	if err != nil {
		t.Fatal(err)
	}
	if len(view.Targets) != 1 {
		t.Fatalf("%d targets, want 1", len(view.Targets))
	}
	return view.Targets[0]
}

// The whole path: connect, upload, post, and a real River client picking the
// job up from the same transaction that created the post.
func TestPostIsPublishedEndToEnd(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	img := e.upload(t, alice, "image/png", []byte("PNG-BYTES"))

	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "launch day", MediaIDs: []uuid.UUID{img}, AccountIDs: []uuid.UUID{acct},
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(view.Targets) != 1 || view.Targets[0].Status != "pending" {
		t.Fatalf("targets %+v", view.Targets)
	}

	rc, err := river.NewClient(riverpgxv5.New(e.pool), &river.Config{
		Queues:            map[string]river.QueueConfig{river.QueueDefault: {MaxWorkers: 2}},
		Workers:           e.workers,
		FetchPollInterval: 200 * time.Millisecond,
		Logger:            slog.New(slog.DiscardHandler),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := rc.Start(ctx); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = rc.Stop(context.Background()) })

	deadline := time.Now().Add(15 * time.Second)
	var tgt db.PostTarget
	for time.Now().Before(deadline) {
		if tgt = e.target(t, alice, view.Post.ID); tgt.Status == "published" {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if tgt.Status != "published" {
		t.Fatalf("target is %q after 15s (last error %v)", tgt.Status, deref(tgt.LastError))
	}
	if deref(tgt.RemoteUrl) != "https://discord.com/channels/g/c/m1" {
		t.Errorf("remote url %q", deref(tgt.RemoteUrl))
	}
	e.discord.mu.Lock()
	defer e.discord.mu.Unlock()
	if len(e.discord.files) != 1 || e.discord.files[0] != "PNG-BYTES" {
		t.Errorf("discord received files %q", e.discord.files)
	}
}

func TestCreatePostReportsEveryIssueAndCreatesNothing(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	_, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text:       strings.Repeat("a", 2001),
		AccountIDs: []uuid.UUID{acct, uuid.New()},
	})
	var ve *service.ValidationError
	if !errors.As(err, &ve) {
		t.Fatalf("got %v, want a ValidationError", err)
	}
	var got []string
	for _, i := range ve.Issues {
		got = append(got, i.Field)
	}
	if strings.Join(got, ",") != "account_ids,text" {
		t.Errorf("issues on %v, want the unknown account and the text", got)
	}

	var posts, queued int
	_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM posts").Scan(&posts)
	_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM river_job").Scan(&queued)
	if posts != 0 || queued != 0 {
		t.Errorf("rejected post left %d posts and %d jobs behind", posts, queued)
	}
}

func TestCreatePostChecksUploadsAgainstStorage(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	notUploaded, err := e.svc.ReserveUpload(ctx, alice, "image/png", 10, service.VideoFacts{})
	if err != nil {
		t.Fatal(err)
	}

	// Reserved as an image, uploaded as something else.
	disguised, err := e.svc.ReserveUpload(ctx, alice, "image/png", 10, service.VideoFacts{})
	if err != nil {
		t.Fatal(err)
	}
	key := strings.TrimSuffix(strings.TrimPrefix(disguised.URL, "https://storage.test/"), "?signed")
	e.storage.put(key, "application/x-msdownload", []byte("MZ"))

	_, err = e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "hi", MediaIDs: []uuid.UUID{notUploaded.MediaID, disguised.MediaID}, AccountIDs: []uuid.UUID{acct},
	})
	var ve *service.ValidationError
	if !errors.As(err, &ve) || len(ve.Issues) != 2 {
		t.Fatalf("got %v, want two media issues", err)
	}
	if !strings.Contains(ve.Issues[0].Message, "not finished uploading") || !strings.Contains(ve.Issues[1].Message, "declared as image/png") {
		t.Errorf("issues %+v", ve.Issues)
	}
}

func TestCreatePostIsIdempotent(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	counts := func() (posts, queued int) {
		_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM posts").Scan(&posts)
		_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM river_job").Scan(&queued)
		return posts, queued
	}
	create := func(key, text string) (service.PostView, error) {
		return e.svc.CreatePost(ctx, alice, service.CreatePostInput{
			Text: text, AccountIDs: []uuid.UUID{acct}, IdempotencyKey: &key,
		})
	}

	first, err := create("key-1", "hello")
	if err != nil {
		t.Fatal(err)
	}
	again, err := create("key-1", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if again.Post.ID != first.Post.ID || len(again.Targets) != 1 {
		t.Errorf("retry returned post %s with %d targets, want %s with 1", again.Post.ID, len(again.Targets), first.Post.ID)
	}
	if posts, queued := counts(); posts != 1 || queued != 1 {
		t.Errorf("one key made %d posts and %d jobs, want 1 and 1", posts, queued)
	}

	if _, err := create("key-2", "hello"); err != nil {
		t.Fatal(err)
	}
	if posts, queued := counts(); posts != 2 || queued != 2 {
		t.Errorf("two keys made %d posts and %d jobs, want 2 and 2", posts, queued)
	}

	t.Run("a key reused for a different post is refused", func(t *testing.T) {
		_, err := create("key-1", "something else")
		var ve *service.ValidationError
		if !errors.As(err, &ve) || ve.Issues[0].Field != "Idempotency-Key" {
			t.Fatalf("got %v, want an Idempotency-Key issue", err)
		}
	})

	t.Run("keys belong to their user", func(t *testing.T) {
		bob := e.user(t, "bob@example.com")
		key := "key-1"
		view, err := e.svc.CreatePost(ctx, bob, service.CreatePostInput{
			Text: "hello", AccountIDs: []uuid.UUID{e.account(t, bob)}, IdempotencyKey: &key,
		})
		if err != nil || view.Post.ID == first.Post.ID {
			t.Fatalf("bob's post with alice's key: %v, id %s", err, view.Post.ID)
		}
	})

	t.Run("concurrent retries make one post", func(t *testing.T) {
		const n = 8
		ids := make([]uuid.UUID, n)
		errs := make([]error, n)
		var wg sync.WaitGroup
		for i := range n {
			wg.Go(func() {
				view, err := create("key-race", "race")
				ids[i], errs[i] = view.Post.ID, err
			})
		}
		wg.Wait()
		for i := range n {
			if errs[i] != nil || ids[i] != ids[0] {
				t.Fatalf("request %d: %v, post %s; want every request to get %s", i, errs[i], ids[i], ids[0])
			}
		}
		var posts int
		_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM posts WHERE idempotency_key = 'key-race'").Scan(&posts)
		if posts != 1 {
			t.Errorf("%d concurrent requests made %d posts, want 1", n, posts)
		}
	})

	t.Run("a retry finds the post after its account is gone", func(t *testing.T) {
		if err := e.svc.DeleteAccount(ctx, alice, acct); err != nil {
			t.Fatal(err)
		}
		view, err := create("key-1", "hello")
		if err != nil || view.Post.ID != first.Post.ID {
			t.Fatalf("got %v, post %s; want the original post", err, view.Post.ID)
		}
	})

	t.Run("an empty key is refused", func(t *testing.T) {
		var br *service.BadRequest
		if _, err := create("", "hello"); !errors.As(err, &br) {
			t.Fatalf("got %v, want a BadRequest", err)
		}
	})
}

func TestSweepDeletesOnlyOldUnattachedUploads(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	png := []byte("\x89PNG fake")
	oldLoose := e.upload(t, alice, "image/png", png)
	oldAttached := e.upload(t, alice, "image/png", png)
	newLoose := e.upload(t, alice, "image/png", png)
	if _, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		MediaIDs: []uuid.UUID{oldAttached}, AccountIDs: []uuid.UUID{acct},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := e.pool.Exec(ctx, "UPDATE media SET created_at = now() - interval '25 hours' WHERE id = ANY($1)",
		[]uuid.UUID{oldLoose, oldAttached}); err != nil {
		t.Fatal(err)
	}
	keys := map[uuid.UUID]string{}
	rows, _ := e.pool.Query(ctx, "SELECT id, object_key FROM media")
	for rows.Next() {
		var id uuid.UUID
		var key string
		_ = rows.Scan(&id, &key)
		keys[id] = key
	}
	rows.Close()

	sweep := jobs.NewSweepMediaWorker(e.pool, e.storage, slog.New(slog.DiscardHandler))
	if err := sweep.Work(ctx, &river.Job[jobs.SweepMediaArgs]{JobRow: &rivertype.JobRow{}}); err != nil {
		t.Fatal(err)
	}

	for id, want := range map[uuid.UUID]bool{oldLoose: false, oldAttached: true, newLoose: true} {
		var exists bool
		_ = e.pool.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM media WHERE id = $1)", id).Scan(&exists)
		if exists != want || e.storage.has(keys[id]) != want {
			t.Errorf("media %s: row %v, object %v; want both %v", id, exists, e.storage.has(keys[id]), want)
		}
	}
}

// The funnel the P1 gate is measured by: a sign-up is counted once, not each
// time a token is minted, and nothing a person wrote reaches analytics.
func TestProductEventsCarryNoPersonalData(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	if _, _, err := e.svc.CreateUserWithToken(ctx, "alice@example.com", "second"); err != nil {
		t.Fatal(err)
	}
	acct := e.account(t, alice)
	if _, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "secret words", AccountIDs: []uuid.UUID{acct}}); err != nil {
		t.Fatal(err)
	}

	if got := strings.Join(e.events.names(), ","); got != "signed_up,account_connected" {
		t.Errorf("events %s, want signed_up,account_connected", got)
	}
	for _, ev := range e.events.events {
		if ev.DistinctID != alice.String() {
			t.Errorf("%s: distinct id %q, want alice's user id", ev.Name, ev.DistinctID)
		}
		for k, v := range ev.Props {
			if s, ok := v.(string); ok && (strings.Contains(s, "alice") || strings.Contains(s, "secret") || strings.Contains(s, "webhook")) {
				t.Errorf("%s carries %s=%q", ev.Name, k, s)
			}
		}
	}
}

func TestAssistedHandoff(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "for the group", Assisted: []string{"whatsapp", "whatsapp"}})
	if err != nil {
		t.Fatal(err)
	}
	if len(view.Targets) != 1 || view.Targets[0].Status != "handing_off" || view.Targets[0].AccountID.Valid {
		t.Fatalf("targets %+v, want one handing_off target with no account", view.Targets)
	}
	var queued int
	_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM river_job").Scan(&queued)
	if queued != 0 {
		t.Errorf("%d publish jobs for a handoff, want none", queued)
	}
	target := view.Targets[0].ID

	done, err := e.svc.CompleteHandoff(ctx, alice, target, true)
	if err != nil || done.Targets[0].Status != "handed_off" || !done.Targets[0].PublishedAt.Valid {
		t.Fatalf("complete: %v, %+v; want handed_off with a time", err, done.Targets)
	}
	if _, err := e.svc.CompleteHandoff(ctx, alice, target, true); err != nil {
		t.Errorf("repeating the same outcome: %v, want it accepted", err)
	}
	if _, err := e.svc.CompleteHandoff(ctx, alice, target, false); !errors.Is(err, service.ErrConflict) {
		t.Errorf("changing the outcome: %v, want ErrConflict", err)
	}

	t.Run("cancelled share sheet", func(t *testing.T) {
		v, _ := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "x", AccountIDs: []uuid.UUID{acct}, Assisted: []string{"whatsapp"}})
		var handoff, direct uuid.UUID
		for _, tg := range v.Targets {
			if tg.Platform == "whatsapp" {
				handoff = tg.ID
			} else {
				direct = tg.ID
			}
		}
		got, err := e.svc.CompleteHandoff(ctx, alice, handoff, false)
		if err != nil {
			t.Fatal(err)
		}
		for _, tg := range got.Targets {
			if tg.ID == handoff && (tg.Status != "failed" || deref(tg.LastError) == "") {
				t.Errorf("cancelled handoff: %+v, want failed with a reason", tg)
			}
		}
		if _, err := e.svc.CompleteHandoff(ctx, alice, direct, true); !errors.Is(err, service.ErrConflict) {
			t.Errorf("completing a direct target: %v, want ErrConflict", err)
		}
	})

	t.Run("another user's target", func(t *testing.T) {
		bob := e.user(t, "bob@example.com")
		if _, err := e.svc.CompleteHandoff(ctx, bob, target, true); !errors.Is(err, service.ErrNotFound) {
			t.Errorf("got %v, want ErrNotFound", err)
		}
	})

	t.Run("phone never reports", func(t *testing.T) {
		stale, _ := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "stale", Assisted: []string{"whatsapp"}})
		fresh, _ := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "fresh", Assisted: []string{"whatsapp"}})
		if _, err := e.pool.Exec(ctx, "UPDATE post_targets SET updated_at = now() - interval '61 minutes' WHERE id = $1",
			stale.Targets[0].ID); err != nil {
			t.Fatal(err)
		}
		expire := jobs.NewExpireHandoffsWorker(db.New(e.pool), slog.New(slog.DiscardHandler))
		if err := expire.Work(ctx, &river.Job[jobs.ExpireHandoffsArgs]{JobRow: &rivertype.JobRow{}}); err != nil {
			t.Fatal(err)
		}
		got, _ := e.svc.GetPost(ctx, alice, stale.Post.ID)
		if tg := got.Targets[0]; tg.Status != "failed" || deref(tg.LastError) != jobs.HandoffExpiredMessage {
			t.Errorf("stale handoff: %+v, want failed as never reported", tg)
		}
		got, _ = e.svc.GetPost(ctx, alice, fresh.Post.ID)
		if tg := got.Targets[0]; tg.Status != "handing_off" {
			t.Errorf("fresh handoff: %+v, want still handing_off", tg)
		}
		// Only handing_off expires: a finished handoff keeps its outcome
		// however old it is.
		if _, err := e.pool.Exec(ctx, "UPDATE post_targets SET updated_at = now() - interval '1 day' WHERE id = $1", target); err != nil {
			t.Fatal(err)
		}
		if err := expire.Work(ctx, &river.Job[jobs.ExpireHandoffsArgs]{JobRow: &rivertype.JobRow{}}); err != nil {
			t.Fatal(err)
		}
		got, _ = e.svc.GetPost(ctx, alice, view.Post.ID)
		if got.Targets[0].Status != "handed_off" {
			t.Errorf("finished handoff became %s", got.Targets[0].Status)
		}
		if _, err := e.svc.CompleteHandoff(ctx, alice, stale.Targets[0].ID, true); !errors.Is(err, service.ErrConflict) {
			t.Errorf("late report: %v, want ErrConflict", err)
		}
	})

	t.Run("reddit and whatsapp each get a handoff", func(t *testing.T) {
		v, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "both", Assisted: []string{"reddit", "whatsapp"}})
		if err != nil {
			t.Fatal(err)
		}
		if len(v.Targets) != 2 {
			t.Fatalf("%d targets, want one for each platform", len(v.Targets))
		}
		for _, tg := range v.Targets {
			if tg.Status != "handing_off" || tg.AccountID.Valid {
				t.Errorf("%s target %+v, want handing_off with no account", tg.Platform, tg)
			}
		}
		// Each is reported alone: Reddit sent, WhatsApp closed without sending.
		for _, tg := range v.Targets {
			if _, err := e.svc.CompleteHandoff(ctx, alice, tg.ID, tg.Platform == "reddit"); err != nil {
				t.Fatal(err)
			}
		}
		got, _ := e.svc.GetPost(ctx, alice, v.Post.ID)
		for _, tg := range got.Targets {
			want := map[string]string{"reddit": "handed_off", "whatsapp": "failed"}[tg.Platform]
			if tg.Status != want {
				t.Errorf("%s is %s, want %s", tg.Platform, tg.Status, want)
			}
		}
	})

	t.Run("rejected requests", func(t *testing.T) {
		later := time.Now().Add(time.Hour)
		for name, in := range map[string]service.CreatePostInput{
			"not assisted": {Text: "x", Assisted: []string{"discord"}},
			"scheduled":    {Text: "x", Assisted: []string{"whatsapp"}, ScheduledAt: &later},
		} {
			var ve *service.ValidationError
			if _, err := e.svc.CreatePost(ctx, alice, in); !errors.As(err, &ve) || ve.Issues[0].Field != "assisted" {
				t.Errorf("%s: got %v, want an issue on assisted", name, err)
			}
		}
	})
}

func TestUsersAreIsolated(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, bob := e.user(t, "alice@example.com"), e.user(t, "bob@example.com")
	aliceAcct := e.account(t, alice)
	aliceImg := e.upload(t, alice, "image/png", []byte("x"))

	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "mine", AccountIDs: []uuid.UUID{aliceAcct}})
	if err != nil {
		t.Fatal(err)
	}

	if _, err := e.svc.GetPost(ctx, bob, view.Post.ID); !errors.Is(err, service.ErrNotFound) {
		t.Errorf("bob read alice's post: %v", err)
	}
	if posts, _ := e.svc.ListPosts(ctx, bob, "", 20); len(posts) != 0 {
		t.Errorf("bob lists %d posts", len(posts))
	}
	if accts, _ := e.svc.ListAccounts(ctx, bob); len(accts) != 0 {
		t.Errorf("bob lists %d accounts", len(accts))
	}
	if err := e.svc.DeleteAccount(ctx, bob, aliceAcct); !errors.Is(err, service.ErrNotFound) {
		t.Errorf("bob deleted alice's account: %v", err)
	}

	bobAcct := e.account(t, bob)
	_, err = e.svc.CreatePost(ctx, bob, service.CreatePostInput{
		Text: "borrowed", MediaIDs: []uuid.UUID{aliceImg}, AccountIDs: []uuid.UUID{aliceAcct, bobAcct},
	})
	var ve *service.ValidationError
	if !errors.As(err, &ve) {
		t.Fatalf("bob posted with alice's account and file: %v", err)
	}
}

// Deleting a user takes everything of theirs with it, including posts that
// reference their uploads. This failed once on a RESTRICT foreign key.
func TestDeletingAUserRemovesEverything(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	img := e.upload(t, alice, "image/png", []byte("PNG"))
	if _, err := e.svc.SetAccountBrand(ctx, alice, acct, "Khepri"); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "bye", MediaIDs: []uuid.UUID{img}, AccountIDs: []uuid.UUID{acct}, Brand: "Khepri",
	}); err != nil {
		t.Fatal(err)
	}
	if _, _, err := e.svc.IssueAgentKey(ctx, alice, "Muse", service.ScopeRead); err != nil {
		t.Fatal(err)
	}

	if _, err := e.pool.Exec(ctx, "DELETE FROM users WHERE id = $1", alice); err != nil {
		t.Fatalf("delete user: %v", err)
	}
	var left int
	_ = e.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM posts) + (SELECT count(*) FROM media)
		+ (SELECT count(*) FROM accounts) + (SELECT count(*) FROM post_targets)
		+ (SELECT count(*) FROM agent_keys) + (SELECT count(*) FROM brands)`).Scan(&left)
	if left != 0 {
		t.Fatalf("%d rows survived their user", left)
	}
}

func TestDeleteUserRemovesTheirUploadsFromStorage(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	acct := e.account(t, alice)
	attached := e.upload(t, alice, "image/png", []byte("PNG"))
	e.upload(t, alice, "image/png", []byte("PNG loose"))
	e.upload(t, bob, "image/png", []byte("PNG bob"))
	scheduled := time.Now().Add(time.Hour)
	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "bye", MediaIDs: []uuid.UUID{attached}, AccountIDs: []uuid.UUID{acct}, ScheduledAt: &scheduled,
	})
	if err != nil {
		t.Fatal(err)
	}
	// In the bucket with no row: an upload whose row was swept, say.
	stray := "uploads/" + alice.String() + "/stray.png"
	e.storage.put(stray, "image/png", []byte("PNG stray"))

	objects := func(user uuid.UUID) int {
		e.storage.mu.Lock()
		defer e.storage.mu.Unlock()
		n := 0
		for key := range e.storage.objects {
			if strings.HasPrefix(key, "uploads/"+user.String()+"/") {
				n++
			}
		}
		return n
	}
	if n := objects(alice); n != 3 {
		t.Fatalf("%d objects before, want 3", n)
	}

	// Storage down: nothing is deleted, so the call can be made again.
	e.storage.failDeletes = true
	if _, err := e.svc.DeleteUser(ctx, alice); err == nil {
		t.Fatal("want an error while storage is down")
	}
	e.storage.failDeletes = false
	if _, err := e.svc.GetPost(ctx, alice, view.Post.ID); err != nil {
		t.Fatalf("the user's post after a failed delete: %v", err)
	}

	id, removed, err := e.svc.DeleteUserByEmail(ctx, " Alice@Example.com ")
	if err != nil {
		t.Fatal(err)
	}
	if id != alice || removed != 3 {
		t.Fatalf("deleted %s with %d objects, want %s with 3", id, removed, alice)
	}
	if n := objects(alice); n != 0 {
		t.Fatalf("%d of the user's objects are still in storage", n)
	}
	if n := objects(bob); n != 1 {
		t.Fatalf("another user has %d objects, want 1", n)
	}
	var left int
	_ = e.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM users WHERE id = $1) + (SELECT count(*) FROM posts)
		+ (SELECT count(*) FROM accounts) + (SELECT count(*) FROM post_targets) + (SELECT count(*) FROM api_tokens WHERE user_id = $1)
		+ (SELECT count(*) FROM media WHERE user_id = $1)`, alice).Scan(&left)
	if left != 0 {
		t.Fatalf("%d rows survived their user", left)
	}

	// The post's job is still queued. It finds no target and posts nothing.
	if err := e.runJob(t, view.Targets[0].ID, 1); err == nil {
		t.Fatal("job for a deleted user's post: want it cancelled")
	}
	if n := e.discord.posts.Load(); n != 0 {
		t.Fatalf("%d requests reached the platform, want none", n)
	}

	if _, err := e.svc.DeleteUser(ctx, alice); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("second delete: %v, want not found", err)
	}
	if _, _, err := e.svc.DeleteUserByEmail(ctx, "nobody@example.com"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("unknown email: %v, want not found", err)
	}
}

func TestCredentialsAreSealedAtRest(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)

	var raw []byte
	if err := e.pool.QueryRow(ctx, "SELECT credentials FROM accounts WHERE id = $1", acct).Scan(&raw); err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(raw, []byte("secret-token")) {
		t.Fatal("the webhook token is stored in plaintext")
	}
}

func TestConnectDiscordRejectsForeignURLs(t *testing.T) {
	e := setup(t)
	alice := e.user(t, "alice@example.com")
	_, err := e.svc.ConnectDiscord(context.Background(), alice, "https://internal.example/api/webhooks/1/x", nil)
	var br *service.BadRequest
	if !errors.As(err, &br) {
		t.Fatalf("got %v, want BadRequest", err)
	}
}

func TestWorkerOutcomes(t *testing.T) {
	type outcome struct {
		status    string
		cancelled bool
		errText   string
		event     string // what analytics records; empty while it will retry
		// interrupted: the post may be live, and the client warns before a retry.
		interrupted bool
	}
	cases := map[string]struct {
		prepare func(e *env, targetID, accountID uuid.UUID)
		attempt int
		want    outcome
	}{
		"published": {
			prepare: func(*env, uuid.UUID, uuid.UUID) {},
			attempt: 1,
			want:    outcome{status: "published", event: "target_published"},
		},
		"platform rejects: no retry": {
			prepare: func(e *env, _, _ uuid.UUID) { e.discord.postStatus.Store(http.StatusBadRequest) },
			attempt: 1,
			want:    outcome{status: "failed", cancelled: true, errText: "stub failure", event: "target_failed:rejected"},
		},
		"platform down: retry": {
			prepare: func(e *env, _, _ uuid.UUID) { e.discord.postStatus.Store(http.StatusBadGateway) },
			attempt: 1,
			want:    outcome{status: "pending", errText: "502"},
		},
		"platform down on the last attempt: give up": {
			prepare: func(e *env, _, _ uuid.UUID) { e.discord.postStatus.Store(http.StatusBadGateway) },
			attempt: 10,
			want:    outcome{status: "failed", errText: "502", event: "target_failed:retries_exhausted"},
		},
		"previous attempt died mid-request: do not risk a duplicate": {
			prepare: func(e *env, targetID, _ uuid.UUID) {
				_, _ = e.pool.Exec(context.Background(), "UPDATE post_targets SET status = 'publishing' WHERE id = $1", targetID)
			},
			attempt: 2,
			want:    outcome{status: "failed", cancelled: true, errText: "interrupted", event: "target_failed:interrupted", interrupted: true},
		},
		"account disconnected after posting": {
			prepare: func(e *env, _, accountID uuid.UUID) {
				_, _ = e.pool.Exec(context.Background(), "DELETE FROM accounts WHERE id = $1", accountID)
			},
			attempt: 1,
			want:    outcome{status: "failed", cancelled: true, errText: "disconnected", event: "target_failed:disconnected"},
		},
	}

	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			e := setup(t)
			alice := e.user(t, "alice@example.com")
			acct := e.account(t, alice)
			view, err := e.svc.CreatePost(context.Background(), alice, service.CreatePostInput{Text: "hi", AccountIDs: []uuid.UUID{acct}})
			if err != nil {
				t.Fatal(err)
			}
			targetID := view.Targets[0].ID
			tc.prepare(e, targetID, acct)
			e.events.reset()

			jobErr := e.runJob(t, targetID, tc.attempt)

			var cancel *river.JobCancelError
			if errors.As(jobErr, &cancel) != tc.want.cancelled {
				t.Errorf("job error %v, cancelled want %v", jobErr, tc.want.cancelled)
			}
			tgt := e.target(t, alice, view.Post.ID)
			if tgt.Status != tc.want.status {
				t.Errorf("status %q, want %q", tgt.Status, tc.want.status)
			}
			if tgt.Interrupted != tc.want.interrupted {
				t.Errorf("interrupted %v, want %v", tgt.Interrupted, tc.want.interrupted)
			}
			if !strings.Contains(deref(tgt.LastError), tc.want.errText) {
				t.Errorf("last error %q, want it to mention %q", deref(tgt.LastError), tc.want.errText)
			}
			want := []string{}
			if tc.want.event != "" {
				want = append(want, tc.want.event)
			}
			if got := e.events.names(); strings.Join(got, ",") != strings.Join(want, ",") {
				t.Errorf("events %v, want %v", got, want)
			}
			for _, ev := range e.events.events {
				if ev.DistinctID != alice.String() || ev.Props["platform"] != "discord" {
					t.Errorf("event %+v: want alice's id and the platform", ev)
				}
			}
		})
	}
}

// WEB-001: a failed target is sent again by a new job, through a real River
// client, even though the first job's arguments are still taken.
func TestRetryTargetPublishesAgain(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "again", AccountIDs: []uuid.UUID{acct}})
	if err != nil {
		t.Fatal(err)
	}
	targetID := view.Targets[0].ID

	// The first attempt died mid-request: failed, and maybe live.
	_, _ = e.pool.Exec(ctx, "UPDATE post_targets SET status = 'publishing' WHERE id = $1", targetID)
	if err := e.runJob(t, targetID, 2); err == nil {
		t.Fatal("interrupted attempt: want the job cancelled")
	}
	if tgt := e.target(t, alice, view.Post.ID); tgt.Status != "failed" || !tgt.Interrupted {
		t.Fatalf("target %+v, want failed and interrupted", tgt)
	}
	// The first job ran to completion, as one that found its target already
	// failed does. River would drop a second job with the same arguments.
	if _, err := e.pool.Exec(ctx, "UPDATE river_job SET state = 'completed', finalized_at = now()"); err != nil {
		t.Fatal(err)
	}

	retried, err := e.svc.RetryTarget(ctx, alice, targetID)
	if err != nil {
		t.Fatal(err)
	}
	if tgt := retried.Targets[0]; tgt.Status != "pending" || tgt.Interrupted || tgt.LastError != nil {
		t.Fatalf("after retry %+v, want pending with the failure cleared", tgt)
	}

	rc, err := river.NewClient(riverpgxv5.New(e.pool), &river.Config{
		Queues:            map[string]river.QueueConfig{river.QueueDefault: {MaxWorkers: 2}},
		Workers:           e.workers,
		FetchPollInterval: 200 * time.Millisecond,
		Logger:            slog.New(slog.DiscardHandler),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := rc.Start(ctx); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = rc.Stop(context.Background()) })

	deadline := time.Now().Add(15 * time.Second)
	var tgt db.PostTarget
	for time.Now().Before(deadline) {
		if tgt = e.target(t, alice, view.Post.ID); tgt.Status == "published" {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if tgt.Status != "published" {
		t.Fatalf("target is %q after 15s (last error %v)", tgt.Status, deref(tgt.LastError))
	}
	if n := e.discord.posts.Load(); n != 1 {
		t.Errorf("discord received %d posts, want 1", n)
	}
}

func TestRetryTargetRefusesWhatCannotBeSentAgain(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	acct := e.account(t, alice)

	post := func(in service.CreatePostInput) uuid.UUID {
		t.Helper()
		view, err := e.svc.CreatePost(ctx, alice, in)
		if err != nil {
			t.Fatal(err)
		}
		return view.Targets[0].ID
	}
	failed := func() uuid.UUID {
		t.Helper()
		id := post(service.CreatePostInput{Text: "no", AccountIDs: []uuid.UUID{acct}})
		e.discord.postStatus.Store(http.StatusBadRequest)
		defer e.discord.postStatus.Store(http.StatusOK)
		if err := e.runJob(t, id, 1); err == nil {
			t.Fatal("want the rejected post cancelled")
		}
		return id
	}

	pending := post(service.CreatePostInput{Text: "on its way", AccountIDs: []uuid.UUID{acct}})
	published := post(service.CreatePostInput{Text: "landed", AccountIDs: []uuid.UUID{acct}})
	if err := e.runJob(t, published, 1); err != nil {
		t.Fatal(err)
	}
	handoff := post(service.CreatePostInput{Text: "for the group", Assisted: []string{"whatsapp"}})
	if _, err := e.svc.CompleteHandoff(ctx, alice, handoff, false); err != nil {
		t.Fatal(err)
	}
	rejected := failed()

	cases := map[string]struct {
		user   uuid.UUID
		target uuid.UUID
		want   string // the conflict's message; empty for not found
	}{
		"pending":        {alice, pending, "only a post that was not sent"},
		"published":      {alice, published, "only a post that was not sent"},
		"assisted":       {alice, handoff, "from the phone"},
		"someone else's": {bob, rejected, ""},
		"no such target": {alice, uuid.New(), ""},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := e.svc.RetryTarget(ctx, tc.user, tc.target)
			var conflict *service.Conflict
			switch {
			case tc.want == "" && !errors.Is(err, service.ErrNotFound):
				t.Errorf("error %v, want not found", err)
			case tc.want != "" && (!errors.As(err, &conflict) || !strings.Contains(conflict.Message, tc.want)):
				t.Errorf("error %v, want a conflict mentioning %q", err, tc.want)
			}
		})
	}

	// Disconnecting the account leaves its failed targets nowhere to go.
	if _, err := e.pool.Exec(ctx, "DELETE FROM accounts WHERE id = $1", acct); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.RetryTarget(ctx, alice, rejected); !errors.Is(err, service.ErrConflict) {
		t.Errorf("disconnected: %v, want a conflict", err)
	}
	var queued int
	_ = e.pool.QueryRow(ctx, "SELECT count(*) FROM river_job WHERE args->>'retry' IS NOT NULL").Scan(&queued)
	if queued != 0 {
		t.Errorf("%d retry jobs queued by refused retries, want none", queued)
	}
}

func TestWorkerDoesNotRepublish(t *testing.T) {
	e := setup(t)
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	view, err := e.svc.CreatePost(context.Background(), alice, service.CreatePostInput{Text: "once", AccountIDs: []uuid.UUID{acct}})
	if err != nil {
		t.Fatal(err)
	}

	for range 2 {
		if err := e.runJob(t, view.Targets[0].ID, 1); err != nil {
			t.Fatal(err)
		}
	}
	if n := e.discord.posts.Load(); n != 1 {
		t.Fatalf("discord received %d posts, want 1", n)
	}
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}

// BRAND-001. The brand is a label, not a tenant: it is set and cleared on an
// account the user owns, and another user's account answers "not found", the
// same as an account that does not exist.
func TestAccountBrand(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	acctID := e.account(t, alice)

	accounts, err := e.svc.ListAccounts(ctx, alice)
	if err != nil {
		t.Fatal(err)
	}
	if len(accounts) != 1 || accounts[0].Brand != nil {
		t.Fatalf("a new account has a brand: %+v", accounts)
	}

	got, err := e.svc.SetAccountBrand(ctx, alice, acctID, "  Aaru  ")
	if err != nil {
		t.Fatal(err)
	}
	if got.Brand == nil || *got.Brand != "Aaru" {
		t.Fatalf("brand = %v, want Aaru with the space trimmed", got.Brand)
	}
	if accounts, err = e.svc.ListAccounts(ctx, alice); err != nil || accounts[0].Brand == nil || *accounts[0].Brand != "Aaru" {
		t.Fatalf("the list does not carry the brand: %+v, %v", accounts, err)
	}

	// Exactly at the limit, in characters: 40 two-byte letters are 80 bytes.
	if _, err := e.svc.SetAccountBrand(ctx, alice, acctID, strings.Repeat("é", service.MaxBrandLength)); err != nil {
		t.Fatalf("a brand of exactly %d characters was refused: %v", service.MaxBrandLength, err)
	}
	var bad *service.BadRequest
	if _, err := e.svc.SetAccountBrand(ctx, alice, acctID, strings.Repeat("é", service.MaxBrandLength+1)); !errors.As(err, &bad) {
		t.Fatalf("a brand one character too long: got %v, want a BadRequest", err)
	}

	if _, err := e.svc.SetAccountBrand(ctx, bob, acctID, "Mine now"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("bob labelled alice's account: got %v, want ErrNotFound", err)
	}
	if _, err := e.svc.SetAccountBrand(ctx, alice, uuid.New(), "Aaru"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("an account that does not exist: got %v, want ErrNotFound", err)
	}

	if got, err = e.svc.SetAccountBrand(ctx, alice, acctID, "   "); err != nil || got.Brand != nil {
		t.Fatalf("a blank brand did not clear it: %v, %v", got.Brand, err)
	}
}

func TestRefusedCredentialsMarkTheAccount(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	other := e.account(t, alice)

	post := func(text string, account uuid.UUID) service.PostView {
		t.Helper()
		view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: text, AccountIDs: []uuid.UUID{account}})
		if err != nil {
			t.Fatal(err)
		}
		return view
	}
	marked := func() map[uuid.UUID]bool {
		t.Helper()
		accts, err := e.svc.ListAccounts(ctx, alice)
		if err != nil {
			t.Fatal(err)
		}
		out := map[uuid.UUID]bool{}
		for _, a := range accts {
			out[a.ID] = a.NeedsReconnectAt.Valid
		}
		return out
	}

	// A post the platform rejects is about the post, not the account.
	rejected := post("no", acct)
	e.discord.postStatus.Store(http.StatusBadRequest)
	_ = e.runJob(t, rejected.Targets[0].ID, 1)
	if marked()[acct] {
		t.Fatal("a rejected post marked the account")
	}

	first := post("one", acct)
	queued := post("two", acct)

	// The webhook is gone: Discord answers 401.
	e.discord.postStatus.Store(http.StatusUnauthorized)
	if err := e.runJob(t, first.Targets[0].ID, 1); err == nil {
		t.Fatal("want the job cancelled")
	}
	e.discord.postStatus.Store(http.StatusOK)
	if got := marked(); !got[acct] || got[other] {
		t.Fatalf("marked %v, want only the refused account", got)
	}
	if tgt := e.target(t, alice, first.Post.ID); tgt.Status != "failed" {
		t.Fatalf("target %s, want failed", tgt.Status)
	}

	// What was already queued for the account fails without asking again.
	before := e.discord.posts.Load()
	if err := e.runJob(t, queued.Targets[0].ID, 1); err == nil {
		t.Fatal("want the queued job cancelled")
	}
	if n := e.discord.posts.Load(); n != before {
		t.Fatalf("%d more requests reached the platform, want none", n-before)
	}
	tgt := e.target(t, alice, queued.Post.ID)
	if tgt.Status != "failed" || tgt.LastError == nil || !strings.Contains(*tgt.LastError, "needs reconnecting") {
		t.Fatalf("queued target %s %v, want failed asking for a reconnect", tgt.Status, tgt.LastError)
	}

	// A new post to it is refused at the door; the other account still works.
	_, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "three", AccountIDs: []uuid.UUID{acct, other}})
	var ve *service.ValidationError
	if !errors.As(err, &ve) || len(ve.Issues) != 1 || ve.Issues[0].AccountID == nil || *ve.Issues[0].AccountID != acct {
		t.Fatalf("got %v, want one issue on the marked account", err)
	}
	ok := post("four", other)
	if err := e.runJob(t, ok.Targets[0].ID, 1); err != nil {
		t.Fatal(err)
	}
}

func TestCancelPostRemovesAnUnsentPost(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	acct := e.account(t, alice)
	at := time.Now().Add(time.Hour)
	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "later", AccountIDs: []uuid.UUID{acct}, ScheduledAt: &at})
	if err != nil {
		t.Fatal(err)
	}
	targetID := view.Targets[0].ID

	if err := e.svc.CancelPost(ctx, bob, view.Post.ID); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("another user's cancel: %v, want not found", err)
	}
	if err := e.svc.CancelPost(ctx, alice, view.Post.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.GetPost(ctx, alice, view.Post.ID); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("after cancel: %v, want not found", err)
	}
	// The job is still queued. When its time comes it finds no target and
	// stops for good, without a request to the platform.
	if err := e.runJob(t, targetID, 1); err == nil {
		t.Fatal("job for a cancelled post: want it cancelled")
	}
	if n := e.discord.posts.Load(); n != 0 {
		t.Fatalf("%d requests reached the platform, want none", n)
	}
	if err := e.svc.CancelPost(ctx, alice, view.Post.ID); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("second cancel: %v, want not found", err)
	}
}

func TestReschedulePostMovesAnUnsentPost(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	bob := e.user(t, "bob@example.com")
	acct := e.account(t, alice)
	at := time.Now().Add(time.Hour)
	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "later", AccountIDs: []uuid.UUID{acct}, ScheduledAt: &at})
	if err != nil {
		t.Fatal(err)
	}
	oldTarget := view.Targets[0].ID

	later := time.Now().Add(48 * time.Hour).Truncate(time.Microsecond)
	if _, err := e.svc.ReschedulePost(ctx, bob, view.Post.ID, later); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("another user's reschedule: %v, want not found", err)
	}
	moved, err := e.svc.ReschedulePost(ctx, alice, view.Post.ID, later)
	if err != nil {
		t.Fatal(err)
	}
	if !moved.Post.ScheduledAt.Equal(later) {
		t.Fatalf("scheduled at %v, want %v", moved.Post.ScheduledAt, later)
	}
	if len(moved.Targets) != 1 || moved.Targets[0].ID == oldTarget || moved.Targets[0].Status != "pending" {
		t.Fatalf("targets %+v, want one new pending target", moved.Targets)
	}
	newTarget := moved.Targets[0].ID

	var scheduled time.Time
	if err := e.pool.QueryRow(ctx,
		"SELECT scheduled_at FROM river_job WHERE args->>'target_id' = $1", newTarget.String()).Scan(&scheduled); err != nil {
		t.Fatalf("job for the new target: %v", err)
	}
	if !scheduled.Equal(later) {
		t.Fatalf("job scheduled at %v, want %v", scheduled, later)
	}

	// The job from before the move fires at the old time and must not post.
	if err := e.runJob(t, oldTarget, 1); err == nil {
		t.Fatal("job for the replaced target: want it cancelled")
	}
	if n := e.discord.posts.Load(); n != 0 {
		t.Fatalf("%d requests reached the platform, want none", n)
	}
	// The new one posts, once.
	if err := e.runJob(t, newTarget, 1); err != nil {
		t.Fatal(err)
	}
	if n := e.discord.posts.Load(); n != 1 {
		t.Fatalf("%d requests reached the platform, want 1", n)
	}

	// A time already past means now.
	second, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "soon", AccountIDs: []uuid.UUID{acct}, ScheduledAt: &at})
	if err != nil {
		t.Fatal(err)
	}
	before := time.Now().Add(-time.Second)
	now, err := e.svc.ReschedulePost(ctx, alice, second.Post.ID, time.Now().Add(-24*time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	if now.Post.ScheduledAt.Before(before) {
		t.Fatalf("scheduled at %v, want now", now.Post.ScheduledAt)
	}
}

func TestAPostThatStartedSendingCannotBeCancelledOrMoved(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	later := time.Now().Add(time.Hour)

	for _, status := range []string{"publishing", "published", "failed"} {
		view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: status, AccountIDs: []uuid.UUID{acct}})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := e.pool.Exec(ctx, "UPDATE post_targets SET status = $2 WHERE id = $1", view.Targets[0].ID, status); err != nil {
			t.Fatal(err)
		}
		var conflict *service.Conflict
		if err := e.svc.CancelPost(ctx, alice, view.Post.ID); !errors.As(err, &conflict) {
			t.Fatalf("%s: cancel: %v, want a conflict", status, err)
		}
		if _, err := e.svc.ReschedulePost(ctx, alice, view.Post.ID, later); !errors.As(err, &conflict) {
			t.Fatalf("%s: reschedule: %v, want a conflict", status, err)
		}
		if tgt := e.target(t, alice, view.Post.ID); tgt.ID != view.Targets[0].ID || tgt.Status != status {
			t.Fatalf("%s: target changed to %+v", status, tgt)
		}
	}
}

// VID-001: what a client read from a video is stored with the upload, since
// the server cannot measure a file, and nonsense is refused.
func TestReserveUploadKeepsWhatTheClientReadFromAVideo(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")

	stored := func(facts service.VideoFacts, contentType string) db.Medium {
		t.Helper()
		up, err := e.svc.ReserveUpload(ctx, alice, contentType, 10, facts)
		if err != nil {
			t.Fatal(err)
		}
		rows, err := e.q.GetMediaByIDs(ctx, db.GetMediaByIDsParams{UserID: alice, Ids: []uuid.UUID{up.MediaID}})
		if err != nil || len(rows) != 1 {
			t.Fatalf("media row: %v, %d rows", err, len(rows))
		}
		return rows[0]
	}

	m := stored(service.VideoFacts{DurationMS: 12_345, Width: 1080, Height: 1920}, "video/mp4")
	if m.DurationMs == nil || *m.DurationMs != 12_345 || m.Width == nil || *m.Width != 1080 || m.Height == nil || *m.Height != 1920 {
		t.Errorf("video facts not stored: %+v", m)
	}
	if m := stored(service.VideoFacts{}, "video/mp4"); m.DurationMs != nil || m.Width != nil || m.Height != nil {
		t.Errorf("an unknown value must be stored as NULL: %+v", m)
	}
	if m := stored(service.VideoFacts{DurationMS: 5000, Width: 10, Height: 10}, "image/png"); m.DurationMs != nil || m.Width != nil {
		t.Errorf("an image must not carry video facts: %+v", m)
	}

	for name, facts := range map[string]service.VideoFacts{
		"negative length":      {DurationMS: -1},
		"longer than a day":    {DurationMS: 24*60*60*1000 + 1},
		"width without height": {Width: 1080},
		"absurd width":         {Width: 100_001, Height: 10},
		"negative height":      {Width: 10, Height: -10},
	} {
		var bad *service.BadRequest
		if _, err := e.svc.ReserveUpload(ctx, alice, "video/mp4", 10, facts); !errors.As(err, &bad) {
			t.Errorf("%s: got %v, want a bad request", name, err)
		}
	}
}

// An option set for one destination is stored with its target, reaches the
// publisher, comes back on the post, and survives a reschedule, which
// replaces the targets.
func TestTargetOptionsReachThePublisher(t *testing.T) {
	e := setup(t)
	e.discord.forum.Store(true)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	at := time.Now().Add(time.Hour)

	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "the body", AccountIDs: []uuid.UUID{acct}, ScheduledAt: &at,
		Options: map[uuid.UUID]map[string]string{acct: {"title": "  Release notes  "}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := string(view.Targets[0].Options); got != `{"title": "Release notes"}` && got != `{"title":"Release notes"}` {
		t.Fatalf("stored options %s, want the trimmed title", got)
	}

	moved, err := e.svc.ReschedulePost(ctx, alice, view.Post.ID, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if err := e.runJob(t, moved.Targets[0].ID, 1); err != nil {
		t.Fatal(err)
	}
	if tgt := e.target(t, alice, view.Post.ID); tgt.Status != "published" {
		t.Fatalf("target is %q (%v)", tgt.Status, deref(tgt.LastError))
	}
	e.discord.mu.Lock()
	defer e.discord.mu.Unlock()
	if len(e.discord.threadNames) != 1 || e.discord.threadNames[0] != "Release notes" {
		t.Errorf("thread names %q, want the title the author set", e.discord.threadNames)
	}
}

func TestCreatePostRefusesOptionsItCannotUse(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	other := e.account(t, alice)

	_, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "hello", AccountIDs: []uuid.UUID{acct},
		Options: map[uuid.UUID]map[string]string{
			acct:  {"title": strings.Repeat("a", 101), "subreddit": "golang"},
			other: {"title": "not a destination"},
		},
	})
	var ve *service.ValidationError
	if !errors.As(err, &ve) {
		t.Fatalf("got %v, want a ValidationError", err)
	}
	var got []string
	for _, i := range ve.Issues {
		got = append(got, i.Field)
	}
	slices.Sort(got)
	if strings.Join(got, ",") != "options,options.subreddit,options.title" {
		t.Errorf("issues on %v, want the stray account, the unknown key and the long title", got)
	}

	// A value of only spaces is a field left empty, not an option.
	view, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{
		Text: "hello", AccountIDs: []uuid.UUID{acct},
		Options: map[uuid.UUID]map[string]string{other: {"title": "   "}},
	})
	if err != nil {
		t.Fatalf("blank options were refused: %v", err)
	}
	if got := string(view.Targets[0].Options); got != "{}" {
		t.Errorf("stored options %s, want none", got)
	}
}

// The digest of a post without options must not change now that options are
// part of it: a client retrying across the deploy would be told its key was
// reused for a different post.
func TestOptionsChangeTheIdempotencyDigestOnlyWhenSet(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user(t, "alice@example.com")
	acct := e.account(t, alice)
	key := "k1"
	in := service.CreatePostInput{Text: "hello", AccountIDs: []uuid.UUID{acct}, IdempotencyKey: &key}

	first, err := e.svc.CreatePost(ctx, alice, in)
	if err != nil {
		t.Fatal(err)
	}
	in.Options = map[uuid.UUID]map[string]string{acct: {"title": " "}}
	again, err := e.svc.CreatePost(ctx, alice, in)
	if err != nil || again.Post.ID != first.Post.ID {
		t.Fatalf("a blank option made it a different request: %v", err)
	}
	in.Options = map[uuid.UUID]map[string]string{acct: {"title": "Named"}}
	if _, err := e.svc.CreatePost(ctx, alice, in); err == nil {
		t.Fatal("the same key was accepted for a post with different options")
	}
}
