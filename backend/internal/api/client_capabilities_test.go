package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestMediaSourceTranscodePolicyValidationAndRoundTrip(t *testing.T) {
	db, mux := newTestDB(t)

	rec := doRequest(t, mux, "POST", "/media-sources", `{"type":"jellyfin","name":"J","base_url":"http://127.0.0.1:1","transcode_fallback":true,"transcode_user_choice":true}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	var created struct {
		ID                  string `json:"id"`
		TranscodeFallback   bool   `json:"transcode_fallback"`
		TranscodeUserChoice bool   `json:"transcode_user_choice"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if !created.TranscodeFallback || !created.TranscodeUserChoice {
		t.Fatalf("created policy = %+v, want both true", created)
	}

	// A user choice without the fallback itself is refused.
	bad := doRequest(t, mux, "PUT", "/media-sources/"+created.ID, `{"type":"jellyfin","name":"J","base_url":"http://127.0.0.1:1","transcode_fallback":false,"transcode_user_choice":true}`)
	if bad.Code != http.StatusBadRequest {
		t.Fatalf("invalid policy: status %d, want 400: %s", bad.Code, bad.Body.String())
	}

	// Omitting the new fields on an update keeps the saved policy.
	keep := doRequest(t, mux, "PUT", "/media-sources/"+created.ID, `{"type":"jellyfin","name":"J2","base_url":"http://127.0.0.1:1"}`)
	if keep.Code != http.StatusOK {
		t.Fatalf("update: %d %s", keep.Code, keep.Body.String())
	}
	var kept struct {
		TranscodeFallback   bool `json:"transcode_fallback"`
		TranscodeUserChoice bool `json:"transcode_user_choice"`
	}
	if err := json.Unmarshal(keep.Body.Bytes(), &kept); err != nil {
		t.Fatal(err)
	}
	if !kept.TranscodeFallback || !kept.TranscodeUserChoice {
		t.Fatalf("policy cleared by omitted fields: %+v", kept)
	}

	// Off for all devices, and the policy is visible on the guide entry.
	off := doRequest(t, mux, "PUT", "/media-sources/"+created.ID, `{"type":"jellyfin","name":"J2","base_url":"http://127.0.0.1:1","transcode_fallback":true,"transcode_user_choice":false}`)
	if off.Code != http.StatusOK {
		t.Fatalf("update off: %d %s", off.Code, off.Body.String())
	}
	var offResp struct {
		TranscodeFallback   bool `json:"transcode_fallback"`
		TranscodeUserChoice bool `json:"transcode_user_choice"`
	}
	json.Unmarshal(off.Body.Bytes(), &offResp)
	if !offResp.TranscodeFallback || offResp.TranscodeUserChoice {
		t.Fatalf("policy after disable user choice = %+v", offResp)
	}
	_ = db
	_ = context.Background()
}

func TestClientCapabilitiesReportedByDeviceAnnotateEPG(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)

	// Make the seed source allow transcode fallback and a per-device choice.
	if err := db.Exec(context.Background(), "UPDATE media_source SET transcode_fallback = 1, transcode_user_choice = 1 WHERE id = 'ms'"); err != nil {
		t.Fatal(err)
	}

	create := doRequest(t, mux, "POST", "/devices", `{"name":"Browser","platform":"web"}`)
	if create.Code != http.StatusCreated {
		t.Fatalf("create device: %d %s", create.Code, create.Body.String())
	}
	var dev struct {
		Token string `json:"token"`
	}
	json.Unmarshal(create.Body.Bytes(), &dev)
	if dev.Token == "" {
		t.Fatal("no device token")
	}

	// A session cannot report device capabilities: the endpoint needs the
	// token of the playback device itself.
	session := httptest.NewRequest("PUT", "/client-capabilities", strings.NewReader(`{"video_codecs":["h264"]}`))
	session.Header.Set("Authorization", "Bearer "+testSessionToken)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, session)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("session PUT /client-capabilities = %d, want 401: %s", rec.Code, rec.Body.String())
	}

	body := `{"video_codecs":["h264","vp9"],"audio_codecs":["aac"],"containers":["mp4"],"local_transcode":true}`
	req := httptest.NewRequest("PUT", "/client-capabilities", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+dev.Token)
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("PUT /client-capabilities = %d, want 204: %s", rec.Code, rec.Body.String())
	}

	// The seed item is mpeg4/avi/aac: not in this device's codecs/containers.
	epgReq := httptest.NewRequest("GET", "/epg?channel_id=c1", nil)
	epgReq.Header.Set("Authorization", "Bearer "+dev.Token)
	epgRec := httptest.NewRecorder()
	mux.ServeHTTP(epgRec, epgReq)
	if epgRec.Code != http.StatusOK {
		t.Fatalf("GET /epg: %d %s", epgRec.Code, epgRec.Body.String())
	}
	var entries []map[string]any
	if err := json.Unmarshal(epgRec.Body.Bytes(), &entries); err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		t.Fatalf("entries = %d", len(entries))
	}
	e := entries[0]
	if e["transcode_fallback"] != true || e["transcode_user_choice"] != true {
		t.Errorf("source policy missing on entry: %v", e)
	}
	if e["client_supports"] != false {
		t.Errorf("client_supports = %v, want false for mpeg4/avi", e["client_supports"])
	}

	// Capabilities that include the item's format report true.
	body2 := `{"video_codecs":["mpeg4"],"audio_codecs":["aac"],"containers":["avi"]}`
	req = httptest.NewRequest("PUT", "/client-capabilities", strings.NewReader(body2))
	req.Header.Set("Authorization", "Bearer "+dev.Token)
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("second PUT /client-capabilities = %d: %s", rec.Code, rec.Body.String())
	}
	epgReq = httptest.NewRequest("GET", "/epg?channel_id=c1", nil)
	epgReq.Header.Set("Authorization", "Bearer "+dev.Token)
	epgRec = httptest.NewRecorder()
	mux.ServeHTTP(epgRec, epgReq)
	json.Unmarshal(epgRec.Body.Bytes(), &entries)
	if entries[0]["client_supports"] != true {
		t.Errorf("client_supports = %v, want true for mpeg4/avi/aac", entries[0]["client_supports"])
	}
}

func TestClientCapabilitiesStoresWebCodecsAndRemuxFields(t *testing.T) {
	db, mux := newTestDB(t)
	create := doRequest(t, mux, "POST", "/devices", `{"name":"Browser","platform":"web"}`)
	if create.Code != http.StatusCreated {
		t.Fatalf("create device: %d %s", create.Code, create.Body.String())
	}
	var dev struct {
		Token string `json:"token"`
	}
	json.Unmarshal(create.Body.Bytes(), &dev)
	body := `{"video_codecs":["h264","hevc"],"audio_codecs":["aac"],"containers":["mkv"],"local_transcode":true,"local_remux":true,"webcodecs_video_decode":["H264","VP9"],"webcodecs_audio_decode":["AAC"]}`
	req := httptest.NewRequest("PUT", "/client-capabilities", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+dev.Token)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("PUT /client-capabilities = %d, want 204: %s", rec.Code, rec.Body.String())
	}
	var rows []struct {
		CapabilitiesJSON *string `db:"capabilities_json"`
	}
	if err := db.Query(context.Background(), &rows, "SELECT capabilities_json FROM device WHERE capabilities_json IS NOT NULL"); err != nil {
		t.Fatal(err)
	}
	if len(rows) != 1 || rows[0].CapabilitiesJSON == nil {
		t.Fatalf("stored capability rows = %d", len(rows))
	}
	var stored clientCapabilities
	if err := json.Unmarshal([]byte(*rows[0].CapabilitiesJSON), &stored); err != nil {
		t.Fatal(err)
	}
	if !stored.LocalRemux || !stored.LocalTranscode {
		t.Fatalf("local flags = remux:%v transcode:%v", stored.LocalRemux, stored.LocalTranscode)
	}
	if len(stored.WebCodecsVideoDecode) != 2 || stored.WebCodecsVideoDecode[0] != "h264" || stored.WebCodecsAudioDecode[0] != "aac" {
		t.Fatalf("webcodecs lists = %v / %v", stored.WebCodecsVideoDecode, stored.WebCodecsAudioDecode)
	}
}
