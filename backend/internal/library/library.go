// Package library publishes and reads the cards of the library screen (issue
// #153): one card per series, per movie and per other item, instead of one row
// per catalogue item.
//
// It exists because browsing and programming are different questions. The
// catalogue is a list of playable items — a 262-series library is 13,800 episode
// rows — while the screen a person opens to browse shows a series once, with its
// cover, and its episodes only when asked. Grouping the episodes into their
// series costs about half a second of disk per request (the aggregate GET /series
// pays, measured on a production-sized database), so the materialization
// publishes the cards and the endpoint reads them, the way the coverage digests
// of issue #142 work.
package library

import (
	"context"
	"net/url"
	"sort"
	"strings"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// The shapes a card takes. Episodes never have a card of their own: they are
// what a series card groups.
const (
	KindSeries = "series"
	KindMovie  = "movie"
	KindOther  = "other"
)

// Card is one row of library_card: what the library screen shows.
type Card struct {
	Kind          string `json:"kind"`
	MediaSourceID string `json:"media_source_id"`
	GroupKey      string `json:"group_key"`
	Title         string `json:"title"`
	EpisodeCount  int    `json:"episode_count"`
	DurationMs    int64  `json:"duration_ms"`
	Genres        string `json:"genres"`
	AddedAt       int64  `json:"added_at"`
	Airings       int    `json:"airings"`
	NextAiringAt  *int64 `json:"next_airing_at"`
	Channels      int    `json:"channels"`
	// CoverURL is where the screen fetches the art from, built here so a client
	// never has to know how a card resolves to an image; nil when the source has
	// no art for it.
	CoverURL *string `json:"cover_url"`
	// SeriesExternalID is what the episode list of a series card is asked for
	// by. Nil when the source keys its series by title alone.
	SeriesExternalID *string `json:"series_external_id"`
}

// coverURL is the endpoint that serves a card's art, with the source's image tag
// as a version: a source that re-uploads the poster changes the tag, and the
// browser fetches again instead of showing the old picture for a day.
func coverURL(kind, groupKey, tag string) *string {
	u := "/library/" + url.PathEscape(kind) + "/" + url.PathEscape(groupKey) + "/cover?tag=" + url.QueryEscape(tag)
	return &u
}

// seriesRow is one grouped series, as the publication query returns it.
type seriesRow struct {
	MediaSourceID    string
	GroupKey         string
	Title            string
	EpisodeCount     int
	DurationMs       int64
	Genres           string
	AddedAt          int64
	Airings          int
	NextAiringAt     *int64
	Channels         int
	SeriesExternalID *string
	SeriesCoverID    *string
	SeriesCoverTag   *string
	ItemCoverID      *string
	ItemCoverTag     *string
}

// itemRow is one standalone item (movie or other).
type itemRow struct {
	ID            string
	MediaSourceID string
	Kind          string
	Title         string
	DurationMs    int64
	Genres        string
	AddedAt       int64
	Airings       int
	NextAiringAt  *int64
	Channels      int
	ExternalID    string
	CoverTag      *string
}

// seriesGroupSQL groups the episodes of a series into one row: the identity
// (media source plus external id, or the folded title when the source has
// none), the counts, and the art to show.
//
// The series' own art is preferred over an episode's, and the episode's primary
// image is the fallback: a source whose series has no poster still has episode
// thumbnails, and a card with the wrong art beats a card with none.
//
// It takes (now, tenant_id).
const seriesGroupSQL = `
SELECT c.media_source_id,
       COALESCE(NULLIF(c.series_external_id, ''), 'title:' || LOWER(TRIM(COALESCE(c.series_title, '')))) AS group_key,
       TRIM(COALESCE(MAX(c.series_title), '')) AS title,
       COUNT(*) AS episode_count,
       COALESCE(CAST(AVG(c.duration_ms) AS INTEGER), 0) AS duration_ms,
       COALESCE(GROUP_CONCAT(DISTINCT NULLIF(c.genres, '')), '') AS genres,
       COALESCE(MAX(c.date_added), 0) AS added_at,
       COALESCE(SUM(v.airings), 0) AS airings,
       MAX(CASE WHEN v.next_airing_at >= ? THEN v.next_airing_at END) AS next_airing_at,
       COALESCE(MAX(sv.channels), 0) AS channels,
       MAX(NULLIF(c.series_external_id, '')) AS series_external_id,
       MAX(CASE WHEN c.series_image_primary_tag IS NOT NULL THEN c.series_external_id END) AS series_cover_id,
       MAX(CASE WHEN c.series_image_primary_tag IS NOT NULL THEN c.series_image_primary_tag END) AS series_cover_tag,
       MAX(CASE WHEN c.image_primary_tag IS NOT NULL THEN c.external_id END) AS item_cover_id,
       MAX(CASE WHEN c.image_primary_tag IS NOT NULL THEN c.image_primary_tag END) AS item_cover_tag
FROM catalog_item c
LEFT JOIN catalog_coverage v
       ON v.tenant_id = c.tenant_id AND v.catalog_item_id = c.id
LEFT JOIN series_coverage sv
       ON sv.tenant_id = c.tenant_id
      AND sv.media_source_id = c.media_source_id
      AND sv.series_external_id = c.series_external_id
WHERE c.tenant_id = ? AND c.kind = 'episode'
GROUP BY c.media_source_id, group_key`

// itemCardSQL is the same for the things that stand alone. It takes (now,
// tenant_id).
const itemCardSQL = `
SELECT c.id, c.media_source_id, c.kind, c.title, c.duration_ms,
       COALESCE(c.genres, '') AS genres, COALESCE(c.date_added, 0) AS added_at,
       COALESCE(v.airings, 0) AS airings,
       CASE WHEN v.next_airing_at >= ? THEN v.next_airing_at END AS next_airing_at,
       COALESCE(v.channels, 0) AS channels,
       c.external_id, c.image_primary_tag AS cover_tag
FROM catalog_item c
LEFT JOIN catalog_coverage v
       ON v.tenant_id = c.tenant_id AND v.catalog_item_id = c.id
WHERE c.tenant_id = ? AND c.kind IN ('movie', 'other')`

// Refresh replaces the tenant's cards with ones built from the catalogue and
// the two coverage digests.
//
// It runs after those digests are published (the airing and channel counts come
// from them), in one transaction: no reader ever sees the table half replaced,
// and a failure leaves the previous cards in place.
func Refresh(ctx context.Context, db storage.DB, tenantID string, now int64) error {
	var series []seriesRow
	if err := db.Query(ctx, &series, seriesGroupSQL, now, tenantID); err != nil {
		return err
	}
	var items []itemRow
	if err := db.Query(ctx, &items, itemCardSQL, now, tenantID); err != nil {
		return err
	}

	cards := make([]Card, 0, len(series)+len(items))
	// coverID is the id the art is asked for at the source: the series id when
	// the card shows series art, the item id otherwise. It is resolved here
	// because only the publication knows which of the two the row came from.
	coverIDs := make([]*string, 0, len(series)+len(items))
	coverTags := make([]*string, 0, len(series)+len(items))

	for _, s := range series {
		title := s.Title
		if title == "" {
			title = "Untitled series"
		}
		card := Card{
			Kind:             KindSeries,
			MediaSourceID:    s.MediaSourceID,
			GroupKey:         s.GroupKey,
			Title:            title,
			EpisodeCount:     s.EpisodeCount,
			DurationMs:       s.DurationMs,
			Genres:           dedupeGenres(s.Genres),
			AddedAt:          s.AddedAt,
			Airings:          s.Airings,
			NextAiringAt:     s.NextAiringAt,
			Channels:         s.Channels,
			SeriesExternalID: s.SeriesExternalID,
		}
		coverID, coverTag := s.ItemCoverID, s.ItemCoverTag
		if s.SeriesCoverID != nil && s.SeriesCoverTag != nil {
			coverID, coverTag = s.SeriesCoverID, s.SeriesCoverTag
		}
		if coverTag != nil {
			card.CoverURL = coverURL(KindSeries, card.GroupKey, *coverTag)
		}
		cards = append(cards, card)
		coverIDs = append(coverIDs, coverID)
		coverTags = append(coverTags, coverTag)
	}

	for _, it := range items {
		kind := KindMovie
		if it.Kind == "other" {
			kind = KindOther
		}
		card := Card{
			Kind:          kind,
			MediaSourceID: it.MediaSourceID,
			GroupKey:      it.ID,
			Title:         it.Title,
			EpisodeCount:  1,
			DurationMs:    it.DurationMs,
			Genres:        dedupeGenres(it.Genres),
			AddedAt:       it.AddedAt,
			Airings:       it.Airings,
			NextAiringAt:  it.NextAiringAt,
			Channels:      it.Channels,
		}
		if it.CoverTag != nil {
			card.CoverURL = coverURL(kind, card.GroupKey, *it.CoverTag)
		}
		cards = append(cards, card)
		coverIDs = append(coverIDs, &it.ExternalID)
		coverTags = append(coverTags, it.CoverTag)
	}

	return db.Transact(ctx, func(tx storage.DB) error {
		if err := tx.Exec(ctx, `DELETE FROM library_card WHERE tenant_id = ?`, tenantID); err != nil {
			return err
		}
		for i := range cards {
			c := cards[i]
			if err := tx.Exec(ctx,
				`INSERT INTO library_card (tenant_id, kind, media_source_id, group_key, title, title_norm,
				   episode_count, duration_ms, genres, added_at, airings, next_airing_at, channels,
				   cover_external_id, cover_tag, series_external_id)
				 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
				tenantID, c.Kind, c.MediaSourceID, c.GroupKey, c.Title, catalogsync.FoldText(c.Title),
				c.EpisodeCount, c.DurationMs, c.Genres, c.AddedAt, c.Airings, c.NextAiringAt, c.Channels,
				coverIDs[i], coverTags[i], c.SeriesExternalID,
			); err != nil {
				return err
			}
		}
		return nil
	})
}

// dedupeGenres turns the comma-separated genres of a card's items into one
// sorted, deduplicated list. Episodes inherit their series' genres, so
// duplicates are the norm and not the exception.
func dedupeGenres(raw string) string {
	if raw == "" {
		return ""
	}
	seen := make(map[string]bool)
	var out []string
	for _, part := range strings.Split(raw, ",") {
		g := strings.TrimSpace(part)
		if g == "" || seen[g] {
			continue
		}
		seen[g] = true
		out = append(out, g)
	}
	sort.Strings(out)
	return strings.Join(out, ",")
}
