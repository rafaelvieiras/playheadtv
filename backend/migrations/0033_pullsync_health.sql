-- Issue #115: a pull sweep reports how it went, and can be incremental.
--
-- Before: a failed sweep was visible only in the container log. `last_synced_at`
-- was written at the END of a successful sweep, so a source that kept failing
-- looked exactly like one that was simply stale, and a 502 on the manual endpoint
-- was the only trace an operator could act on. Every sweep also re-listed the
-- whole remote catalog, so its cost grew with the library, not with the change.
--
-- After:
--   last_sync_started_at  when the current/last sweep began (written before the
--                         listing, so a sweep that hangs is visible too).
--   last_sync_error       the reason the last sweep failed, cleared by the next
--                         success. Free text, truncated by the writer.
--   last_full_sync_at     when a sweep last listed the WHOLE catalog. An
--                         incremental sweep only fetches what changed after
--                         last_synced_at and never deletes, so deletions are
--                         found by the next full sweep.
--
-- Nullable and additive: NULL is every existing row, which makes the next sweep
-- of each source a full one.
ALTER TABLE media_source ADD COLUMN last_sync_started_at INTEGER;
ALTER TABLE media_source ADD COLUMN last_sync_error TEXT;
ALTER TABLE media_source ADD COLUMN last_full_sync_at INTEGER;
