-- Two indexes the guide reader was missing (migration 0041).
--
-- GET /epg/changes summarizes every channel's rows inside a range, and answers
-- with a token per channel instead of a body. Without an index that starts
-- with tenant_id, SQLite found the tenant through the series index and read the
-- whole table to keep the rows that overlap the range: on a 138k-row guide that
-- was 5.2 seconds per call, so the cheap call was the expensive one.
--
--   idx_epg_entry_tenant_window — the range scan the token needs
--     (start_at <= end AND end_at >= start), in the order the summary walks.
--   idx_epg_entry_tenant_end — MAX(end_at), which the same call reports as the
--     horizon. A plain MAX over 138k rows was another 5.1 seconds; with the
--     index it reads one entry.
--
-- Measured on a copy of the production database: 5.21 s → 0.12 s for the range
-- and 5.06 s → 0.007 s for the horizon.

CREATE INDEX IF NOT EXISTS idx_epg_entry_tenant_window ON epg_entry(tenant_id, start_at);

CREATE INDEX IF NOT EXISTS idx_epg_entry_tenant_end ON epg_entry(tenant_id, end_at);
