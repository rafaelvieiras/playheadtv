-- Transcode fallback policy per media source and runtime capabilities reported
-- by playback clients.
--
-- transcode_fallback lets the admin allow the client to ask the source
-- (Jellyfin now, other media servers later) for a transcoded stream when the
-- client cannot decode the item natively. transcode_user_choice decides whether
-- a device may turn that fallback off/on for itself: when 0 the admin's rule is
-- authoritative, when 1 the device preference applies. Both default off so an
-- existing install behaves exactly as before.
ALTER TABLE media_source ADD COLUMN transcode_fallback INTEGER NOT NULL DEFAULT 0 CHECK (transcode_fallback IN (0, 1));
ALTER TABLE media_source ADD COLUMN transcode_user_choice INTEGER NOT NULL DEFAULT 0 CHECK (transcode_user_choice IN (0, 1));

-- What a playback client says it can decode (video/audio codecs, containers,
-- local transcode availability, optional per-item results). Stored as JSON on
-- the device row so the server can answer "does this client support the item"
-- without guessing, and no existing device query changes shape.
ALTER TABLE device ADD COLUMN capabilities_json TEXT;
ALTER TABLE device ADD COLUMN capabilities_updated_at INTEGER;
