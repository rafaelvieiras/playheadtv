package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestParseAllowedOriginsNormalizesAndRejectsWildcardsAndPaths(t *testing.T) {
	origins, warnings := ParseAllowedOrigins(
		" https://Web.Example/ , http://localhost:5173, https://web.example, *, https://x.example/path, https://x.example?y=1 ",
	)
	want := []string{"https://web.example", "http://localhost:5173"}
	if len(origins) != len(want) {
		t.Fatalf("origins = %v, want %v (warnings: %v)", origins, want, warnings)
	}
	for i := range want {
		if origins[i] != want[i] {
			t.Errorf("origins[%d] = %q, want %q", i, origins[i], want[i])
		}
	}
	if len(warnings) != 3 {
		t.Fatalf("warnings = %v, want 3 (wildcard and two path/query entries)", warnings)
	}
	for _, origin := range origins {
		if origin == "*" || strings.Contains(origin, "*") {
			t.Fatalf("wildcard leaked into allowed origins: %v", origins)
		}
	}
}

func TestCORSPreflightAllowedOriginReturns204BeforeAuth(t *testing.T) {
	_, mux := newTestDB(t)
	h := WithCORS([]string{"https://web.example"}, mux)

	req := httptest.NewRequest("OPTIONS", "/epg/changes?start=0&end=1000", nil)
	req.Header.Set("Origin", "https://web.example")
	req.Header.Set("Access-Control-Request-Method", "GET")
	req.Header.Set("Access-Control-Request-Headers", "authorization,if-none-match")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusNoContent {
		t.Fatalf("preflight status = %d, want 204: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "https://web.example" {
		t.Errorf("Access-Control-Allow-Origin = %q", got)
	}
	methods := rec.Header().Get("Access-Control-Allow-Methods")
	for _, method := range []string{"GET", "POST", "PUT", "DELETE", "OPTIONS"} {
		if !strings.Contains(methods, method) {
			t.Errorf("Access-Control-Allow-Methods = %q, missing %s", methods, method)
		}
	}
	headers := rec.Header().Get("Access-Control-Allow-Headers")
	for _, header := range []string{"Authorization", "Content-Type", "If-None-Match", "Range"} {
		if !strings.Contains(strings.ToLower(headers), strings.ToLower(header)) {
			t.Errorf("Access-Control-Allow-Headers = %q, missing %s", headers, header)
		}
	}
	if !strings.Contains(strings.Join(rec.Header().Values("Vary"), ","), "Origin") {
		t.Errorf("Vary = %q, want Origin", rec.Header().Values("Vary"))
	}
}

func TestCORSDisallowedOriginGetsNoAccessControlHeaders(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)
	h := WithCORS([]string{"https://web.example"}, mux)

	req := httptest.NewRequest("GET", "/epg/changes?start=0&end=4000000", nil)
	req.Header.Set("Origin", "https://evil.example")
	req.Header.Set("Authorization", "Bearer "+testSessionToken)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", rec.Code, rec.Body.String())
	}
	assertNoAccessControlHeaders(t, rec.Header())

	preflight := httptest.NewRequest("OPTIONS", "/epg/changes", nil)
	preflight.Header.Set("Origin", "https://evil.example")
	preflight.Header.Set("Access-Control-Request-Method", "GET")
	preflightRec := httptest.NewRecorder()
	h.ServeHTTP(preflightRec, preflight)
	if preflightRec.Code == http.StatusNoContent {
		t.Fatalf("disallowed preflight got 204")
	}
	assertNoAccessControlHeaders(t, preflightRec.Header())
}

func TestCORSHeadersAreOnUnauthorizedResponse(t *testing.T) {
	_, mux := newTestDB(t)
	h := WithCORS([]string{"https://web.example"}, mux)

	req := httptest.NewRequest("GET", "/epg/changes?start=0&end=1000", nil)
	req.Header.Set("Origin", "https://web.example")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d, want 401: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "https://web.example" {
		t.Errorf("401 Access-Control-Allow-Origin = %q", got)
	}
	if got := rec.Header().Get("Access-Control-Expose-Headers"); !strings.Contains(got, "Retry-After") {
		t.Errorf("401 Access-Control-Expose-Headers = %q", got)
	}
}

func TestCORSAllowedOriginReadsEPGWithDeviceBearerAndRevalidates(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)
	h := WithCORS([]string{"https://web.example"}, mux)

	create := doRequest(t, mux, "POST", "/devices", `{"name":"Browser","platform":"linux"}`)
	if create.Code != http.StatusCreated {
		t.Fatalf("create device: %d %s", create.Code, create.Body.String())
	}
	var device struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(create.Body.Bytes(), &device); err != nil || device.Token == "" {
		t.Fatalf("decode device token: %v (%s)", err, create.Body.String())
	}

	origin := "https://web.example"
	urls := []string{"/epg/changes?start=0&end=4000000", "/epg?start=0&end=4000000"}
	for _, path := range urls {
		req := httptest.NewRequest("GET", path, nil)
		req.Header.Set("Origin", origin)
		req.Header.Set("Authorization", "Bearer "+device.Token)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s = %d: %s", path, rec.Code, rec.Body.String())
		}
		if got := rec.Header().Get("Access-Control-Allow-Origin"); got != origin {
			t.Errorf("GET %s Access-Control-Allow-Origin = %q", path, got)
		}
		expose := rec.Header().Get("Access-Control-Expose-Headers")
		for _, want := range []string{"ETag", "Content-Range", "Retry-After"} {
			if !strings.Contains(expose, want) {
				t.Errorf("GET %s Access-Control-Expose-Headers = %q, missing %s", path, expose, want)
			}
		}
		if !strings.Contains(strings.Join(rec.Header().Values("Vary"), ","), "Origin") {
			t.Errorf("GET %s Vary = %v, want Origin", path, rec.Header().Values("Vary"))
		}
		etag := rec.Header().Get("ETag")
		if etag == "" {
			t.Fatalf("GET %s has no ETag", path)
		}

		conditional := httptest.NewRequest("GET", path, nil)
		conditional.Header.Set("Origin", origin)
		conditional.Header.Set("Authorization", "Bearer "+device.Token)
		conditional.Header.Set("If-None-Match", etag)
		notModified := httptest.NewRecorder()
		h.ServeHTTP(notModified, conditional)
		if notModified.Code != http.StatusNotModified {
			t.Fatalf("conditional GET %s = %d, want 304: %s", path, notModified.Code, notModified.Body.String())
		}
		if notModified.Body.Len() != 0 {
			t.Errorf("304 GET %s has a body: %q", path, notModified.Body.String())
		}
		if got := notModified.Header().Get("Access-Control-Allow-Origin"); got != origin {
			t.Errorf("304 GET %s Access-Control-Allow-Origin = %q", path, got)
		}
	}
}

func assertNoAccessControlHeaders(t *testing.T, h http.Header) {
	t.Helper()
	for key := range h {
		if strings.HasPrefix(strings.ToLower(key), "access-control-") {
			t.Errorf("unexpected CORS header %s: %q", key, h.Values(key))
		}
	}
}
