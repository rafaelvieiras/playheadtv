-- Catalogue coverage digest (issue #142, phase 1).
--
-- The listings answer "what airs" and "what never airs" by joining the
-- catalogue to these tables instead of aggregating epg_entry per request: on a
-- production catalogue that aggregate is one to two seconds of disk on every
-- page, and the two listings ask for it again and again. One pass at the end of
-- a materialization publishes it, so every read is a lookup.
--
-- Rows exist only for what airs. An item with no row is an item that never
-- airs, which is what makes the LEFT JOIN ... IS NULL of airing=never cheap.

CREATE TABLE IF NOT EXISTS catalog_coverage (
    tenant_id        TEXT    NOT NULL,
    catalog_item_id  TEXT    NOT NULL,
    -- airings counts the entries of the materialised window that name the item.
    airings          INTEGER NOT NULL,
    -- next_airing_at is the start of the first entry at or after the run's now,
    -- NULL when nothing of the item is scheduled from then on.
    next_airing_at   INTEGER,
    -- channels is how many distinct channels air at least one entry of the item.
    channels         INTEGER NOT NULL,
    PRIMARY KEY (tenant_id, catalog_item_id)
);

-- The channels a series reaches are a property of the series, not of an
-- episode: two episodes on the same channel are one channel, so they cannot be
-- summed from catalog_coverage.
CREATE TABLE IF NOT EXISTS series_coverage (
    tenant_id         TEXT    NOT NULL,
    media_source_id   TEXT    NOT NULL,
    series_external_id TEXT,
    series_title      TEXT    NOT NULL,
    channels          INTEGER NOT NULL,
    PRIMARY KEY (tenant_id, media_source_id, series_external_id, series_title)
);
