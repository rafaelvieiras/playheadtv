package mcpserver

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Same defaults/limits as internal/api/catalog_items.go.
const (
	defaultCatalogItemLimit = 50
	maxCatalogItemLimit     = 200
	// Same defaults/limits as the airings listing in internal/api.
	defaultAiringLimit = 100
	maxAiringLimit     = 500
)

func registerCatalogTools(s *mcp.Server, db storage.DB) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "search_catalog",
		Description: "Search/browse synced catalog items (movies, episodes, etc.) by title or series title (case- and accent-insensitive), to find " +
			"catalog_item_id values for building blocks and filler pools. Each item also reports airings and next_airing_at: how many entries of the " +
			"materialised guide name it and when the next one starts, so airing=never answers 'what is in the catalogue but not on air'. " +
			"Mirrors GET /catalog-items.",
	}, searchCatalogHandler(db))
	registerCoverageTools(s, db)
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

func registerCoverageTools(s *mcp.Server, db storage.DB) {
	mcp.AddTool(s, &mcp.Tool{
		Name: "get_catalog_item_airings",
		Description: "Every airing of one catalog item in the materialised guide: channel, kind (program, preroll, midroll, postroll, tail, fallback), " +
			"start and end, the block and block item behind it, the schedule item whose occurrence put it there, and the rotation position " +
			"(series_cycle, series_round, rotation_next) the materializer wrote. Also returns the digest summary: how many airings, when the next " +
			"one is, and on how many channels. Mirrors GET /catalog-items/{id}/airings.",
	}, catalogItemAiringsHandler(db))
	mcp.AddTool(s, &mcp.Tool{
		Name: "get_series_coverage",
		Description: "How much of a series the materialised guide shows and when the rotation will have shown all of it: episodes total, episodes " +
			"that air, share shown, channels, and per occurrence (channel + block item) the rotation size, the cycle in progress, and shown_by " +
			"(the instant the walk returns to the first episode), flagged grid when that instant is already materialised and estimated when it is " +
			"extrapolated from the cycle's pace. Pass the series external id, or an empty one plus the title. Mirrors " +
			"GET /series/{media_source_id}/{external_id}/coverage.",
	}, seriesCoverageHandler(db))
}

type catalogItemAiringsInput struct {
	ID        string `json:"id" jsonschema:"catalog_item id"`
	ChannelID string `json:"channel_id,omitempty" jsonschema:"only the airings on this channel"`
	Kind      string `json:"kind,omitempty" jsonschema:"program, preroll, midroll, postroll, tail or fallback"`
	Start     *int64 `json:"start,omitempty" jsonschema:"only airings overlapping or after this instant (epoch millis)"`
	End       *int64 `json:"end,omitempty" jsonschema:"only airings overlapping or before this instant (epoch millis)"`
	Limit     *int   `json:"limit,omitempty" jsonschema:"max airings to return, 1-500 (default 100)"`
	Offset    *int   `json:"offset,omitempty" jsonschema:"airings to skip, for pagination (default 0)"`
}

type catalogItemAiringsOutput struct {
	CatalogItemID string               `json:"catalog_item_id"`
	Summary       coverage.ItemSummary `json:"summary"`
	Total         int64                `json:"total"`
	Airings       []coverage.Airing    `json:"airings"`
}

func catalogItemAiringsHandler(db storage.DB) mcp.ToolHandlerFor[catalogItemAiringsInput, catalogItemAiringsOutput] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in catalogItemAiringsInput) (*mcp.CallToolResult, catalogItemAiringsOutput, error) {
		limit, offset := defaultAiringLimit, 0
		if in.Limit != nil && *in.Limit > 0 {
			limit = *in.Limit
		}
		if limit > maxAiringLimit {
			limit = maxAiringLimit
		}
		if in.Offset != nil && *in.Offset > 0 {
			offset = *in.Offset
		}
		filter := coverage.AiringFilter{
			TenantID: defaultTenantID, ItemID: in.ID, ChannelID: in.ChannelID, Kind: in.Kind,
			StartAt: in.Start, EndAt: in.End, Limit: limit, Offset: offset,
		}
		if err := filter.Valid(); err != nil {
			return nil, catalogItemAiringsOutput{}, err
		}
		var ids []string
		if err := db.Query(ctx, &ids, "SELECT id FROM catalog_item WHERE tenant_id = ? AND id = ?", defaultTenantID, in.ID); err != nil {
			return nil, catalogItemAiringsOutput{}, err
		}
		if len(ids) == 0 {
			return nil, catalogItemAiringsOutput{}, fmt.Errorf("catalog item %q not found", in.ID)
		}
		airings, total, err := coverage.ItemAirings(ctx, db, filter)
		if err != nil {
			return nil, catalogItemAiringsOutput{}, err
		}
		summary, err := coverage.Summary(ctx, db, defaultTenantID, in.ID)
		if err != nil {
			return nil, catalogItemAiringsOutput{}, err
		}
		if airings == nil {
			airings = []coverage.Airing{}
		}
		return nil, catalogItemAiringsOutput{CatalogItemID: in.ID, Summary: summary, Total: total, Airings: airings}, nil
	}
}

type seriesCoverageInput struct {
	MediaSourceID    string `json:"media_source_id" jsonschema:"media source of the series"`
	SeriesExternalID string `json:"series_external_id,omitempty" jsonschema:"source-native series id; omit only when the source keys series by title"`
	SeriesTitle      string `json:"series_title,omitempty" jsonschema:"series title, required when series_external_id is omitted and used to pin the group when it is given"`
}

func seriesCoverageHandler(db storage.DB) mcp.ToolHandlerFor[seriesCoverageInput, coverage.SeriesCoverage] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, in seriesCoverageInput) (*mcp.CallToolResult, coverage.SeriesCoverage, error) {
		if in.SeriesExternalID == "" && in.SeriesTitle == "" {
			return nil, coverage.SeriesCoverage{}, fmt.Errorf("pass series_external_id or series_title")
		}
		out, err := coverage.LoadSeries(ctx, db, defaultTenantID, in.MediaSourceID, in.SeriesExternalID, in.SeriesTitle, time.Now().UnixMilli())
		if errors.Is(err, coverage.ErrSeriesNotFound) {
			return nil, coverage.SeriesCoverage{}, fmt.Errorf("series %q not found in media source %q", in.SeriesExternalID+in.SeriesTitle, in.MediaSourceID)
		}
		return nil, out, err
	}
}
