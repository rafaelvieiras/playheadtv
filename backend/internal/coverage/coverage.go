package coverage

import (
	"context"

	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage/digest"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Refresh replaces the tenant's digest with one computed from the current
// window. now is the instant next_airing_at counts from.
//
// The statements live in internal/coverage/digest, so a test of a package that
// this one imports over can publish a digest without an import cycle.
func Refresh(ctx context.Context, db storage.DB, tenantID string, now int64) error {
	return digest.Refresh(ctx, db, tenantID, now)
}
