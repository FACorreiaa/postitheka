package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/FACorreiaa/postitheka/internal/db"
)

// MaxBrandLength is counted in characters, not bytes: a brand is a name a
// person typed, and it has to fit on a chip in the composer.
const MaxBrandLength = 40

// MaxDefaultCommentLength is the longest first comment any platform takes
// today (Facebook's). A shorter platform objects in the composer, where the
// person can see which one and why.
const MaxDefaultCommentLength = 5000

// SetAccountBrand labels an account with the product it posts for, making the
// brand when the name is new. An empty brand clears the label. The label
// groups accounts in a client and nothing else: it is not a tenant, and no
// query of a user's accounts is scoped by it.
func (s *Service) SetAccountBrand(ctx context.Context, userID, accountID uuid.UUID, brand string) (Account, error) {
	brand = strings.TrimSpace(brand)
	if utf8.RuneCountInString(brand) > MaxBrandLength {
		return Account{}, &BadRequest{Message: fmt.Sprintf("a brand is at most %d characters", MaxBrandLength)}
	}

	// One transaction, so a label refused because the account is not theirs
	// leaves no brand behind.
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Account{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	qtx := s.q.WithTx(tx)

	acct, err := qtx.SetAccountBrand(ctx, db.SetAccountBrandParams{ID: accountID, UserID: userID, Brand: nilIfBlank(brand)})
	if errors.Is(err, pgx.ErrNoRows) {
		return Account{}, ErrNotFound
	}
	if err != nil {
		return Account{}, err
	}
	if brand != "" {
		if err := qtx.EnsureBrand(ctx, db.EnsureBrandParams{UserID: userID, Name: brand}); err != nil {
			return Account{}, fmt.Errorf("make brand: %w", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return Account{}, err
	}
	return Account(acct), nil
}

// ListBrands is the user's brands that an account or a post carries, by name.
func (s *Service) ListBrands(ctx context.Context, userID uuid.UUID) ([]db.Brand, error) {
	if err := s.q.EnsureAccountBrands(ctx, userID); err != nil {
		return nil, fmt.Errorf("make missing brands: %w", err)
	}
	return s.q.ListBrands(ctx, userID)
}

// SetBrandDefaults sets what a post written under the brand starts with. The
// clients fill it in where the person can see it; nothing here adds it to a
// post. A blank comment clears it.
func (s *Service) SetBrandDefaults(ctx context.Context, userID, brandID uuid.UUID, firstComment string) (db.Brand, error) {
	firstComment = strings.TrimSpace(firstComment)
	if utf8.RuneCountInString(firstComment) > MaxDefaultCommentLength {
		return db.Brand{}, &BadRequest{Message: fmt.Sprintf("a first comment is at most %d characters", MaxDefaultCommentLength)}
	}
	brand, err := s.q.SetBrandDefaults(ctx, db.SetBrandDefaultsParams{ID: brandID, UserID: userID, DefaultFirstComment: nilIfBlank(firstComment)})
	if errors.Is(err, pgx.ErrNoRows) {
		return db.Brand{}, ErrNotFound
	}
	return brand, err
}
