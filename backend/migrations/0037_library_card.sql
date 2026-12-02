-- One row per card of the library screen (issue #153).
--
-- The catalogue screen listed items: one row per episode, so a 262-series
-- catalogue was 13,800 rows of "the thing you actually programme" plus 1,438
-- rows of movie. The library screen shows what a person browses — a series, a
-- movie, a clip — which means grouping the episodes of a series into one card,
-- and it shows them as a grid of covers, so a card carries where its art comes
-- from.
--
-- Grouping 13,800 rows by series per request costs about half a second of disk
-- (measured on the production database: the same aggregate as GET /series), and
-- the library is the page the operator opens first, so the run publishes the
-- cards instead and every read is an ordered scan of ~1,700 rows.
--
-- Nothing here is authoritative: it is derived from catalog_item plus the two
-- coverage digests, and a stale row only reports a slightly old guide.

CREATE TABLE IF NOT EXISTS library_card (
    tenant_id        TEXT    NOT NULL,
    -- kind is the shape of the card: a series (its episodes grouped), a movie,
    -- or any other single item the source holds. Episodes never have a card of
    -- their own — they are what a series card groups.
    kind             TEXT    NOT NULL CHECK (kind IN ('series', 'movie', 'other')),
    media_source_id  TEXT    NOT NULL,
    -- group_key identifies the card inside its kind: the series' external id
    -- (or its folded title when the source has none) for a series, the
    -- catalog_item id otherwise.
    group_key        TEXT    NOT NULL,
    title            TEXT    NOT NULL,
    -- title_norm is the accent- and case-folded title the search matches, so a
    -- query for "esponja" finds "Bob Esponja" without the request folding the
    -- whole table.
    title_norm       TEXT    NOT NULL,
    -- episode_count is how many items the card groups: 1 for a movie, the
    -- number of episodes for a series.
    episode_count    INTEGER NOT NULL,
    -- duration_ms is one item's runtime for a movie and the average episode for
    -- a series (a series has no single duration).
    duration_ms      INTEGER NOT NULL,
    genres           TEXT    NOT NULL,
    -- added_at is the newest date_added of the card's items, for "recently
    -- added" ordering.
    added_at         INTEGER NOT NULL,
    -- airings and channels come from the coverage digests: for a series they are
    -- the sum over its episodes, and the channels it reaches as a series.
    airings          INTEGER NOT NULL,
    next_airing_at   INTEGER,
    channels         INTEGER NOT NULL,
    -- Where the cover comes from, resolved at publication: the source id to ask
    -- for the art (the series id when the card is a series with series art, the
    -- item id otherwise) and the image tag that belongs to it. cover_tag is NULL
    -- when the source has no art, and the screen draws a placeholder.
    cover_external_id TEXT,
    cover_tag        TEXT,
    -- series_external_id is what the episode list of a series card is asked for
    -- by, and NULL for a movie (and for a series its source keys by title).
    series_external_id TEXT,
    PRIMARY KEY (tenant_id, kind, group_key)
);

-- The page order, and the search: the folded title leads so an ordered scan can
-- satisfy ORDER BY title without a sort.
CREATE INDEX IF NOT EXISTS idx_library_card_title ON library_card (tenant_id, title_norm, group_key);
CREATE INDEX IF NOT EXISTS idx_library_card_kind_title ON library_card (tenant_id, kind, title_norm);
-- "Recently added" and "airings" are not the default order, so their indexes are
-- partial-ish in spirit only: they exist because both are offered in the UI.
CREATE INDEX IF NOT EXISTS idx_library_card_added ON library_card (tenant_id, added_at DESC);
