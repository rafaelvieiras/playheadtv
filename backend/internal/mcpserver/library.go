package mcpserver

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/library"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Same defaults/limits as internal/api/library.go.
const (
	defaultLibraryLimit = 60
	maxLibraryLimit     = 200
)

func registerLibraryTools(s *mcp.Server, db storage.DB) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "search_library",
		Description: "Browse the library the way the web UI's grid does: one card per series, per movie and per other item, instead of one row per " +
			"catalogue item. A series card groups its episodes and reports how many there are, their average duration, the channels it reaches " +
			"and how many times the materialised guide airs it. Use it to find what to programme by name; use search_catalog when you need the " +
			"individual episodes. Mirrors GET /library.",
	}, searchLibraryHandler(db))
	mcp.AddTool(s, &mcp.Tool{
		Name: "get_library_card_items",
		Description: "The items a library card groups: the episodes of a series (with season and episode numbers, duration and airings), or the " +
			"film itself. Mirrors GET /library/{kind}/{group_key}/items.",
	}, libraryCardItemsHandler(db))
}

type searchLibraryInput struct {
	Query         string `json:"query,omitempty" jsonschema:"substring to match against card titles, ignoring case and accents; omit to browse"`
	Kind          string `json:"kind,omitempty" jsonschema:"series, movie, other, all (every kind) or browse (series and movies, the default)"`
	MediaSourceID string `json:"media_source_id,omitempty" jsonschema:"only cards of this media source"`
	Genre         string `json:"genre,omitempty" jsonschema:"one whole genre name (matches an entry of the card's comma-separated genres)"`
	Airing        string `json:"airing,omitempty" jsonschema:"any, airs or never: filter by whether the card is in the materialised guide"`
	Sort          string `json:"sort,omitempty" jsonschema:"title (default), duration, added or airings"`
	Limit         *int   `json:"limit,omitempty" jsonschema:"max cards to return, 1-200 (default 60)"`
	Offset        *int   `json:"offset,omitempty" jsonschema:"cards to skip, for pagination (default 0)"`
}

type searchLibraryOutput struct {
	Cards []library.Card `json:"cards"`
	Total int64          `json:"total"`
}

func searchLibraryHandler(db storage.DB) mcp.ToolHandlerFor[searchLibraryInput, searchLibraryOutput] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in searchLibraryInput) (*mcp.CallToolResult, searchLibraryOutput, error) {
		limit, offset := defaultLibraryLimit, 0
		if in.Limit != nil && *in.Limit > 0 {
			limit = *in.Limit
		}
		if limit > maxLibraryLimit {
			limit = maxLibraryLimit
		}
		if in.Offset != nil && *in.Offset > 0 {
			offset = *in.Offset
		}
		filter := library.Filter{
			TenantID:      defaultTenantID,
			Query:         in.Query,
			Kind:          in.Kind,
			MediaSourceID: in.MediaSourceID,
			Genre:         in.Genre,
			Airing:        catalogsync.AiringFilter(in.Airing),
			Sort:          catalogsync.ListingSort(in.Sort),
			Limit:         limit,
			Offset:        offset,
			Now:           time.Now().UnixMilli(),
		}
		if err := filter.Valid(); err != nil {
			return nil, searchLibraryOutput{}, err
		}
		total, err := library.Count(ctx, db, filter)
		if err != nil {
			return nil, searchLibraryOutput{}, err
		}
		cards, err := library.List(ctx, db, filter)
		if err != nil {
			return nil, searchLibraryOutput{}, err
		}
		return nil, searchLibraryOutput{Cards: cards, Total: total}, nil
	}
}

type libraryCardItemsInput struct {
	Kind     string `json:"kind" jsonschema:"the card kind: series, movie or other"`
	GroupKey string `json:"group_key" jsonschema:"the card's group_key, as search_library returns it"`
}

type libraryCardItemsOutput struct {
	Items []library.CardItem `json:"items"`
}

func libraryCardItemsHandler(db storage.DB) mcp.ToolHandlerFor[libraryCardItemsInput, libraryCardItemsOutput] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in libraryCardItemsInput) (*mcp.CallToolResult, libraryCardItemsOutput, error) {
		items, err := library.Items(ctx, db, defaultTenantID, in.Kind, in.GroupKey, time.Now().UnixMilli())
		if errors.Is(err, library.ErrNoCard) {
			return nil, libraryCardItemsOutput{}, fmt.Errorf("library card %s/%s not found", in.Kind, in.GroupKey)
		}
		if err != nil {
			return nil, libraryCardItemsOutput{}, err
		}
		return nil, libraryCardItemsOutput{Items: items}, nil
	}
}
