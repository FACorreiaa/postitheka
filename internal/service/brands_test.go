package service_test

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/FACorreiaa/postitheka/internal/service"
)

// branded is a user with one account carrying a brand.
func (e *env) branded(t *testing.T, email, brand string) (user, acct uuid.UUID) {
	t.Helper()
	user = e.user(t, email)
	acct = e.account(t, user)
	if _, err := e.svc.SetAccountBrand(context.Background(), user, acct, brand); err != nil {
		t.Fatal(err)
	}
	return user, acct
}

func (e *env) brandNames(t *testing.T, user uuid.UUID) []string {
	t.Helper()
	rows, err := e.svc.ListBrands(context.Background(), user)
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, b := range rows {
		names = append(names, b.Name)
	}
	return names
}

// BRAND-002: naming a brand on an account makes its record, once.
func TestNamingABrandMakesIt(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, first := e.branded(t, "alice@example.com", "Khepri")
	second := e.account(t, alice)
	if _, err := e.svc.SetAccountBrand(ctx, alice, second, "Khepri"); err != nil {
		t.Fatalf("the same brand on a second account: %v", err)
	}
	if got := e.brandNames(t, alice); !slices.Equal(got, []string{"Khepri"}) {
		t.Fatalf("brands = %v, want one Khepri", got)
	}

	bob := e.user(t, "bob@example.com")
	if _, err := e.svc.SetAccountBrand(ctx, bob, first, "Stolen"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("labelling another user's account: %v, want ErrNotFound", err)
	}
	var n int
	if err := e.pool.QueryRow(ctx, `SELECT count(*) FROM brands WHERE user_id = $1`, bob).Scan(&n); err != nil || n != 0 {
		t.Fatalf("a refused label left %d brand rows (%v)", n, err)
	}
}

// A brand nothing carries is not offered, and one that only posts carry still is.
func TestListBrandsHoldsOnlyThoseInUse(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, acct := e.branded(t, "alice@example.com", "Kehpri")
	if _, err := e.svc.SetAccountBrand(ctx, alice, acct, "Khepri"); err != nil {
		t.Fatal(err)
	}
	if got := e.brandNames(t, alice); !slices.Equal(got, []string{"Khepri"}) {
		t.Fatalf("brands = %v, want the typo gone", got)
	}

	if _, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "hi", AccountIDs: []uuid.UUID{acct}, Brand: "Khepri"}); err != nil {
		t.Fatal(err)
	}
	if err := e.svc.DeleteAccount(ctx, alice, acct); err != nil {
		t.Fatal(err)
	}
	if got := e.brandNames(t, alice); !slices.Equal(got, []string{"Khepri"}) {
		t.Fatalf("brands = %v, want the one its posts still carry", got)
	}
	if got := e.brandNames(t, e.user(t, "bob@example.com")); len(got) != 0 {
		t.Fatalf("bob sees alice's brands: %v", got)
	}
}

func TestBrandDefaultFirstComment(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, _ := e.branded(t, "alice@example.com", "Khepri")
	bob := e.user(t, "bob@example.com")
	brands, err := e.svc.ListBrands(ctx, alice)
	if err != nil || len(brands) != 1 || brands[0].DefaultFirstComment != nil {
		t.Fatalf("a new brand: %+v, %v", brands, err)
	}
	id := brands[0].ID

	got, err := e.svc.SetBrandDefaults(ctx, alice, id, "  #khepri https://khepri.app\n")
	if err != nil || got.DefaultFirstComment == nil || *got.DefaultFirstComment != "#khepri https://khepri.app" {
		t.Fatalf("set: %+v, %v; want it stored trimmed", got, err)
	}
	if _, err := e.svc.SetBrandDefaults(ctx, bob, id, "mine"); !errors.Is(err, service.ErrNotFound) {
		t.Fatalf("another user's brand: %v, want ErrNotFound", err)
	}
	var bad *service.BadRequest
	if _, err := e.svc.SetBrandDefaults(ctx, alice, id, strings.Repeat("é", service.MaxDefaultCommentLength+1)); !errors.As(err, &bad) {
		t.Fatalf("too long: %v, want a BadRequest", err)
	}
	if _, err := e.svc.SetBrandDefaults(ctx, alice, id, strings.Repeat("é", service.MaxDefaultCommentLength)); err != nil {
		t.Fatalf("exactly at the limit: %v", err)
	}
	if got, err = e.svc.SetBrandDefaults(ctx, alice, id, " "); err != nil || got.DefaultFirstComment != nil {
		t.Fatalf("blank did not clear it: %+v, %v", got, err)
	}
}

func TestPostRemembersItsBrand(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, acct := e.branded(t, "alice@example.com", "Khepri")
	other := e.account(t, alice)
	if _, err := e.svc.SetAccountBrand(ctx, alice, other, "Norviq"); err != nil {
		t.Fatal(err)
	}
	post := func(text, brand string) service.PostView {
		t.Helper()
		v, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: text, AccountIDs: []uuid.UUID{acct}, Brand: brand})
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	khepri := post("under khepri", " Khepri ")
	if khepri.Post.Brand == nil || *khepri.Post.Brand != "Khepri" {
		t.Fatalf("brand = %v, want Khepri", khepri.Post.Brand)
	}
	// Newer posts elsewhere: a quiet brand's posts must not fall off the end.
	post("under norviq", "Norviq")
	if none := post("under none", ""); none.Post.Brand != nil {
		t.Fatalf("a post written under no brand has %q", *none.Post.Brand)
	}

	texts := func(brand string, limit int) []string {
		t.Helper()
		views, err := e.svc.ListPosts(ctx, alice, brand, limit)
		if err != nil {
			t.Fatal(err)
		}
		out := []string{}
		for _, v := range views {
			out = append(out, v.Post.Text)
		}
		return out
	}
	if got := texts("Khepri", 1); !slices.Equal(got, []string{"under khepri"}) {
		t.Fatalf("Khepri's posts = %v", got)
	}
	if got := texts("", 10); len(got) != 3 {
		t.Fatalf("every post = %v, want 3", got)
	}
	if got := texts("Loci", 10); len(got) != 0 {
		t.Fatalf("a brand that is none = %v", got)
	}

	// The post keeps its brand when its account takes another.
	if _, err := e.svc.SetAccountBrand(ctx, alice, acct, "Loci"); err != nil {
		t.Fatal(err)
	}
	if got := texts("Khepri", 10); len(got) != 1 {
		t.Fatalf("relabelling an account moved its posts: %v", got)
	}
}

func TestPostUnderAnotherUsersBrandIsRefused(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.branded(t, "alice@example.com", "Khepri")
	bob := e.user(t, "bob@example.com")
	acct := e.account(t, bob)

	_, err := e.svc.CreatePost(ctx, bob, service.CreatePostInput{Text: "hi", AccountIDs: []uuid.UUID{acct}, Brand: "Khepri"})
	var ve *service.ValidationError
	if !errors.As(err, &ve) || len(ve.Issues) != 1 || ve.Issues[0].Field != "brand" {
		t.Fatalf("got %v, want one issue on brand", err)
	}
	var n int
	if err := e.pool.QueryRow(ctx, `SELECT count(*) FROM posts`).Scan(&n); err != nil || n != 0 {
		t.Fatalf("%d posts stored (%v), want none", n, err)
	}
}

// The same key with another brand is a different post, and a retry of the same
// one still finds it.
func TestIdempotencyKeyCoversTheBrand(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, acct := e.branded(t, "alice@example.com", "Khepri")
	key := "k1"
	in := service.CreatePostInput{Text: "hi", AccountIDs: []uuid.UUID{acct}, Brand: "Khepri", IdempotencyKey: &key}
	first, err := e.svc.CreatePost(ctx, alice, in)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := e.svc.CreatePost(ctx, alice, in); err != nil || again.Post.ID != first.Post.ID {
		t.Fatalf("a retry: %v, %v; want the first post", again.Post.ID, err)
	}
	in.Brand = ""
	var ve *service.ValidationError
	if _, err := e.svc.CreatePost(ctx, alice, in); !errors.As(err, &ve) {
		t.Fatalf("the key reused under no brand: %v, want a ValidationError", err)
	}
}

func TestReschedulingKeepsTheBrand(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice, acct := e.branded(t, "alice@example.com", "Khepri")
	at := time.Now().Add(time.Hour)
	v, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "later", AccountIDs: []uuid.UUID{acct}, Brand: "Khepri", ScheduledAt: &at})
	if err != nil {
		t.Fatal(err)
	}
	if v, err = e.svc.ReschedulePost(ctx, alice, v.Post.ID, at.Add(time.Hour)); err != nil || v.Post.Brand == nil || *v.Post.Brand != "Khepri" {
		t.Fatalf("after moving it: %v, %v", v.Post.Brand, err)
	}
}

// The release before brands had records writes accounts.brand alone, while a
// deploy rolls out or after a rollback. Such a brand works like any other.
func TestABrandLabelledByTheOldReleaseWorks(t *testing.T) {
	ctx := context.Background()
	label := func(t *testing.T) (e *env, alice, acct uuid.UUID) {
		e = setup(t)
		alice = e.user(t, "alice@example.com")
		acct = e.account(t, alice)
		if _, err := e.pool.Exec(ctx, `UPDATE accounts SET brand = 'Khepri' WHERE id = $1`, acct); err != nil {
			t.Fatal(err)
		}
		return e, alice, acct
	}
	t.Run("posting under it", func(t *testing.T) {
		e, alice, acct := label(t)
		v, err := e.svc.CreatePost(ctx, alice, service.CreatePostInput{Text: "hi", AccountIDs: []uuid.UUID{acct}, Brand: "Khepri"})
		if err != nil || v.Post.Brand == nil || *v.Post.Brand != "Khepri" {
			t.Fatalf("got %+v, %v", v.Post, err)
		}
	})
	t.Run("listing it", func(t *testing.T) {
		e, alice, _ := label(t)
		if got := e.brandNames(t, alice); !slices.Equal(got, []string{"Khepri"}) {
			t.Fatalf("brands = %v, want Khepri", got)
		}
	})
}
