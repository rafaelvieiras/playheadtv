package api

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

func credentialsBody(email, password, name, platform string) string {
	b, _ := json.Marshal(map[string]string{
		"email":    email,
		"password": password,
		"name":     name,
		"platform": platform,
	})
	return string(b)
}

func TestPairingCredentialsHappyPath(t *testing.T) {
	db, mux := newTestDB(t)
	seedJellyfinSource(t, db, "https://jellyfin.example.com", "jellyfin-key")
	rec := pairingPost(t, mux, pairingTestRemote, "/pair/credentials",
		credentialsBody(testUserEmail, testUserPassword, "browser-1234", "web"))
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /pair/credentials: got %d %s", rec.Code, rec.Body.String())
	}
	var out struct {
		Status      string `json:"status"`
		DeviceToken string `json:"device_token"`
		JellyfinURL string `json:"jellyfin_url"`
		JellyfinKey string `json:"jellyfin_api_key"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if out.Status != string(domain.PairingApproved) || out.DeviceToken == "" {
		t.Fatalf("response = %+v", out)
	}
	if out.JellyfinURL != "https://jellyfin.example.com" || out.JellyfinKey != "jellyfin-key" {
		t.Fatalf("Jellyfin config = %q / %q", out.JellyfinURL, out.JellyfinKey)
	}

	var devs []domain.Device
	if err := db.Query(context.Background(), &devs, "SELECT "+deviceColumns+" FROM device WHERE tenant_id = ?", DefaultTenantID); err != nil {
		t.Fatal(err)
	}
	if len(devs) != 1 {
		t.Fatalf("device rows = %d, want 1", len(devs))
	}
	if devs[0].Name != "browser-1234" || devs[0].Platform != domain.PlatformWeb {
		t.Fatalf("device = %+v", devs[0])
	}
	if devs[0].APITokenHash != hashToken(out.DeviceToken) || devs[0].APITokenHash == out.DeviceToken {
		t.Fatalf("device token stored raw or with the wrong hash")
	}
	if n := len(pairRows(t, db)); n != 0 {
		t.Fatalf("pairing rows = %d, want 0", n)
	}
}

func TestPairingCredentialsWrongCredentialsAreIndistinguishable(t *testing.T) {
	db, mux := newTestDB(t)
	wrong := pairingPost(t, mux, pairingTestRemote, "/pair/credentials",
		credentialsBody(testUserEmail, "wrong-password", "web", "web"))
	unknown := pairingPost(t, mux, pairingTestRemote, "/pair/credentials",
		credentialsBody("nobody@example.com", testUserPassword, "web", "web"))
	if wrong.Code != http.StatusUnauthorized || unknown.Code != http.StatusUnauthorized {
		t.Fatalf("wrong password %d, unknown e-mail %d; want both 401", wrong.Code, unknown.Code)
	}
	if wrong.Body.String() != unknown.Body.String() {
		t.Fatalf("responses differ: %q vs %q", wrong.Body.String(), unknown.Body.String())
	}
	var counts []int64
	if err := db.Query(context.Background(), &counts, "SELECT COUNT(*) FROM device"); err != nil {
		t.Fatal(err)
	}
	if len(counts) != 1 || counts[0] != 0 {
		t.Fatalf("a failed sign-in created devices: %v", counts)
	}
}

func TestPairingCredentialsNeedsJellyfinUntilConfigured(t *testing.T) {
	db, mux := newTestDB(t)
	body := credentialsBody(testUserEmail, testUserPassword, "browser", "web")
	rec := pairingPost(t, mux, pairingTestRemote, "/pair/credentials", body)
	if rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("without Jellyfin: got %d %s, want 422", rec.Code, rec.Body.String())
	}
	var counts []int64
	if err := db.Query(context.Background(), &counts, "SELECT COUNT(*) FROM device"); err != nil {
		t.Fatal(err)
	}
	if len(counts) != 1 || counts[0] != 0 {
		t.Fatalf("a 422 created a device: %v", counts)
	}

	withConfig, _ := json.Marshal(map[string]string{
		"email":            testUserEmail,
		"password":         testUserPassword,
		"name":             "browser",
		"platform":         "web",
		"jellyfin_url":     "http://jellyfin.example.com:8096",
		"jellyfin_api_key": "first-key",
	})
	rec = pairingPost(t, mux, pairingTestRemote, "/pair/credentials", string(withConfig))
	if rec.Code != http.StatusOK {
		t.Fatalf("with Jellyfin: got %d %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), `"jellyfin_url":"http://jellyfin.example.com:8096"`) || !strings.Contains(rec.Body.String(), `"jellyfin_api_key":"first-key"`) {
		t.Fatalf("response lacks the stored Jellyfin config: %s", rec.Body.String())
	}

	// Once configured, a later sign-in needs no Jellyfin fields and gets the
	// stored values.
	rec = pairingPost(t, mux, pairingTestRemote, "/pair/credentials", body)
	if rec.Code != http.StatusOK {
		t.Fatalf("second sign-in: got %d %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), `"jellyfin_url":"http://jellyfin.example.com:8096"`) || !strings.Contains(rec.Body.String(), `"jellyfin_api_key":"first-key"`) {
		t.Fatalf("second response lacks the stored Jellyfin config: %s", rec.Body.String())
	}
}

func TestPairingCredentialsRejectsInput(t *testing.T) {
	_, mux := newTestDB(t)
	for _, body := range []string{
		`{"email":"` + testUserEmail + `","password":"` + testUserPassword + `","name":"web"}`,
		`{"email":"","password":"x","name":"web","platform":"web"}`,
		`{"email":"` + testUserEmail + `","password":"x","name":"","platform":"web"}`,
		`{"email":"` + testUserEmail + `","password":"` + testUserPassword + `","name":"web","platform":"phone"}`,
	} {
		rec := pairingPost(t, mux, pairingTestRemote, "/pair/credentials", body)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("body %s: got %d %s, want 400", body, rec.Code, rec.Body.String())
		}
	}
}

func TestPairingCredentialsRateLimit(t *testing.T) {
	_, mux := newTestDB(t)
	body := credentialsBody(testUserEmail, "wrong-password", "web", "web")
	for i := 0; i < signInPerAddrLimit; i++ {
		rec := pairingPost(t, mux, pairingTestRemote, "/pair/credentials", body)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d: got %d %s, want 401", i+1, rec.Code, rec.Body.String())
		}
	}
	rec := pairingPost(t, mux, pairingTestRemote, "/pair/credentials",
		credentialsBody(testUserEmail, testUserPassword, "web", "web"))
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("over limit: got %d %s, want 429", rec.Code, rec.Body.String())
	}
}
