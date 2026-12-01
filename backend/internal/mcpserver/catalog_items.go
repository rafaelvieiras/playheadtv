package mcpserver

import (
	"context"
	"fmt"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Same defaults/limits as internal/api/catalog_items.go.
const (
	defaultCatalogItemLimit = 50
	maxCatalogItemLimit     = 200
)

func registerCatalogTools(s *mcp.Server, db storage.DB) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "search_catalog",
		Description: "Search/browse synced catalog items (movies, episodes, etc.) by title or series title (case- and accent-insensitive), to find " +
			"catalog_item_id values for building blocks and filler pools. Each item also reports airings and next_airing_at: how many entries of the " +
			"materialised guide name it and when the next one starts, so airing=never answers 'what is in the catalogue but not on air'. " +
			"Mirrors GET /catalog-items.",
	}, searchCatalogHandler(db))
	mcp.AddTool(s, &mcp.Tool{
		Name: "get_catalog_item",
		Description: "Get one catalog item by id with everything search_catalog returns plus cast, directors, production locations and " +
			"chapters and media segments (intro, outro, ...; empty unless a cut rule set uses them and the Jellyfin server has the API). Mirrors GET /catalog-items/{id}.",
	}, getCatalogItemHandler(db))
}

type getCatalogItemInput struct {
	ID string `json:"id" jsonschema:"catalog_item id"`
}

type getCatalogItemOutput struct {
	Item domain.CatalogItem `json:"item"`
}

func getCatalogItemHandler(db storage.DB) mcp.ToolHandlerFor[getCatalogItemInput, getCatalogItemOutput] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in getCatalogItemInput) (*mcp.CallToolResult, getCatalogItemOutput, error) {
		var rows []domain.CatalogItem
		if err := db.Query(ctx, &rows,
			"SELECT "+catalogsync.DetailColumns+" FROM catalog_item WHERE tenant_id = ? AND id = ?",
			defaultTenantID, in.ID,
		); err != nil {
			return nil, getCatalogItemOutput{}, err
		}
		if len(rows) == 0 {
			return nil, getCatalogItemOutput{}, fmt.Errorf("catalog item %q not found", in.ID)
		}
		if err := catalogsync.LoadRelations(ctx, db, defaultTenantID, rows, true); err != nil {
			return nil, getCatalogItemOutput{}, err
		}
		return nil, getCatalogItemOutput{Item: rows[0]}, nil
	}
}

type searchCatalogInput struct {
	Query            string `json:"query,omitempty" jsonschema:"substring to match against catalog item titles and series titles, ignoring case and accents; omit to browse all"`
	MediaSourceID    string `json:"media_source_id,omitempty" jsonschema:"only items of this media source"`
	Kind             string `json:"kind,omitempty" jsonschema:"movie, episode or other"`
	Genre            string `json:"genre,omitempty" jsonschema:"one whole genre name (matches an entry of the comma-separated genres, not a substring)"`
	SeriesExternalID string `json:"series_external_id,omitempty" jsonschema:"only the episodes of the series with this source-native id"`
	Airing           string `json:"airing,omitempty" jsonschema:"any (default), airs (the item has an entry in the materialised guide) or never (it has none)"`
	Sort             string `json:"sort,omitempty" jsonschema:"title (default), duration, added or airings"`
	Limit            *int   `json:"limit,omitempty" jsonschema:"max results to return, 1-200 (default 50)"`
	Offset           *int   `json:"offset,omitempty" jsonschema:"results to skip, for pagination (default 0)"`
}

type searchCatalogOutput struct {
	Items []catalogsync.ItemWithAirings `json:"items"`
}

func searchCatalogHandler(db storage.DB) mcp.ToolHandlerFor[searchCatalogInput, searchCatalogOutput] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in searchCatalogInput) (*mcp.CallToolResult, searchCatalogOutput, error) {
		limit := defaultCatalogItemLimit
		if in.Limit != nil && *in.Limit > 0 {
			limit = *in.Limit
		}
		if limit > maxCatalogItemLimit {
			limit = maxCatalogItemLimit
		}
		offset := 0
		if in.Offset != nil && *in.Offset > 0 {
			offset = *in.Offset
		}

		filter := catalogsync.ListingFilter{
			TenantID:         defaultTenantID,
			Query:            in.Query,
			MediaSourceID:    in.MediaSourceID,
			Kind:             in.Kind,
			Genre:            in.Genre,
			SeriesExternalID: in.SeriesExternalID,
			Airing:           catalogsync.AiringFilter(in.Airing),
			Sort:             catalogsync.ListingSort(in.Sort),
			Limit:            limit,
			Offset:           offset,
			Now:              time.Now().UnixMilli(),
		}
		if err := filter.Valid(); err != nil {
			return nil, searchCatalogOutput{}, err
		}
		query, args := filter.SQL()
		var items []catalogsync.ItemWithAirings
		if err := db.Query(ctx, &items, query, args...); err != nil {
			return nil, searchCatalogOutput{}, err
		}
		if err := catalogsync.LoadListingRelations(ctx, db, defaultTenantID, items, false); err != nil {
			return nil, searchCatalogOutput{}, err
		}
		return nil, searchCatalogOutput{Items: items}, nil
	}
}
