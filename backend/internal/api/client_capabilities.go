package api

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"time"
)

// Client-reported playback capabilities. The playback client tells the
// backend which video/audio codecs and containers it can play (natively or
// through its own local fallback), and may attach per-item results. The device
// token identifies the reporting row; no other identity is needed.
type clientCapabilities struct {
	VideoCodecs          []string        `json:"video_codecs"`
	AudioCodecs          []string        `json:"audio_codecs"`
	Containers           []string        `json:"containers"`
	LocalTranscode       bool            `json:"local_transcode"`
	LocalRemux           bool            `json:"local_remux"`
	WebCodecsVideoDecode []string        `json:"webcodecs_video_decode"`
	WebCodecsAudioDecode []string        `json:"webcodecs_audio_decode"`
	ItemSupport          map[string]bool `json:"item_support,omitempty"`
}

func registerClientCapabilities(mux Router, db storageDB) {
	mux.HandleFunc("PUT /client-capabilities", putClientCapabilities(db))
}

// storageDB is aliased only to keep the register signature readable without
// importing storage again in every file; it is the same interface.
type storageDB = interface {
	Query(context.Context, any, string, ...any) error
	Exec(context.Context, string, ...any) error
}

func normalizeCapabilityList(in []string, maxItems int) []string {
	seen := make(map[string]bool, len(in))
	out := make([]string, 0, len(in))
	for _, raw := range in {
		for _, part := range strings.FieldsFunc(strings.ToLower(raw), func(r rune) bool {
			return r == ',' || r == ';' || r == ' ' || r == '\t'
		}) {
			part = strings.TrimSpace(part)
			if part == "" || len(part) > 64 || seen[part] {
				continue
			}
			seen[part] = true
			out = append(out, part)
			if len(out) >= maxItems {
				return out
			}
		}
	}
	return out
}

func putClientCapabilities(db storageDB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		deviceID, _ := r.Context().Value(ctxDeviceID).(string)
		if deviceID == "" {
			writeError(w, http.StatusUnauthorized, "a device token is required")
			return
		}
		var req clientCapabilities
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid capabilities body")
			return
		}
		if len(req.VideoCodecs) > 128 || len(req.AudioCodecs) > 128 || len(req.Containers) > 64 ||
			len(req.WebCodecsVideoDecode) > 128 || len(req.WebCodecsAudioDecode) > 128 || len(req.ItemSupport) > 5000 {
			writeError(w, http.StatusBadRequest, "capabilities body is too large")
			return
		}
		normalized := clientCapabilities{
			VideoCodecs:          normalizeCapabilityList(req.VideoCodecs, 64),
			AudioCodecs:          normalizeCapabilityList(req.AudioCodecs, 64),
			Containers:           normalizeCapabilityList(req.Containers, 32),
			LocalTranscode:       req.LocalTranscode,
			LocalRemux:           req.LocalRemux,
			WebCodecsVideoDecode: normalizeCapabilityList(req.WebCodecsVideoDecode, 64),
			WebCodecsAudioDecode: normalizeCapabilityList(req.WebCodecsAudioDecode, 64),
		}
		if len(req.ItemSupport) > 0 {
			normalized.ItemSupport = make(map[string]bool, len(req.ItemSupport))
			for id, supported := range req.ItemSupport {
				id = strings.TrimSpace(id)
				if id != "" && len(id) <= 128 {
					normalized.ItemSupport[id] = supported
				}
			}
		}
		raw, err := json.Marshal(normalized)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "internal error")
			return
		}
		now := time.Now().UnixMilli()
		err = db.Exec(r.Context(),
			"UPDATE device SET capabilities_json = ?, capabilities_updated_at = ? WHERE tenant_id = ? AND id = ?",
			string(raw), now, DefaultTenantID, deviceID,
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

// loadDeviceCapabilities returns the capabilities reported by the device
// authenticating this request, or nil for a session or a device that has not
// reported them yet.
func loadDeviceCapabilities(ctx context.Context, db storageDB) *clientCapabilities {
	deviceID, _ := ctx.Value(ctxDeviceID).(string)
	if deviceID == "" {
		return nil
	}
	var rows []struct {
		CapabilitiesJSON *string
	}
	if err := db.Query(ctx, &rows,
		"SELECT capabilities_json FROM device WHERE tenant_id = ? AND id = ?",
		DefaultTenantID, deviceID,
	); err != nil || len(rows) == 0 || rows[0].CapabilitiesJSON == nil {
		return nil
	}
	var caps clientCapabilities
	if err := json.Unmarshal([]byte(*rows[0].CapabilitiesJSON), &caps); err != nil {
		return nil
	}
	return &caps
}

func canonicalContainer(c string) string {
	switch c {
	case "matroska":
		return "mkv"
	case "mpegts", "ts":
		return "mpegts"
	case "quicktime":
		return "mov"
	case "m4v":
		return "mp4"
	}
	return c
}

func containsFold(list []string, value string) bool {
	value = canonicalContainer(strings.ToLower(strings.TrimSpace(value)))
	for _, item := range list {
		if canonicalContainer(strings.ToLower(item)) == value {
			return true
		}
	}
	return false
}

func containerMatches(supported []string, raw string) bool {
	for _, part := range strings.FieldsFunc(strings.ToLower(raw), func(r rune) bool {
		return r == ',' || r == ';' || r == ' ' || r == '/'
	}) {
		part = canonicalContainer(strings.TrimSpace(part))
		if part == "" {
			continue
		}
		if containsFold(supported, part) {
			return true
		}
		// ffprobe's composite aliases (m4a/3gp/ogv) share the same demuxers.
		switch part {
		case "m4a", "3gp", "3g2", "mj2":
			if containsFold(supported, "mp4") {
				return true
			}
		case "ogv":
			if containsFold(supported, "ogg") {
				return true
			}
		}
	}
	return false
}

func (c *clientCapabilities) supportsItem(itemID string, videoCodec, audioCodec, container *string) bool {
	if c == nil {
		return false
	}
	if itemID != "" && c.ItemSupport != nil {
		if supported, ok := c.ItemSupport[itemID]; ok {
			return supported
		}
	}
	if videoCodec != nil && strings.TrimSpace(*videoCodec) != "" {
		if !containsFold(c.VideoCodecs, *videoCodec) {
			return false
		}
	}
	if audioCodec != nil && strings.TrimSpace(*audioCodec) != "" {
		if !containsFold(c.AudioCodecs, *audioCodec) {
			return false
		}
	}
	if container != nil && strings.TrimSpace(*container) != "" {
		if !containerMatches(c.Containers, *container) {
			return false
		}
	}
	return true
}
