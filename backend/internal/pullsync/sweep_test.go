package pullsync

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// Tests for the sweep behaviour issue #115 added: an incremental listing, page
// retries, a budget that grows with the catalog, a transactional apply, and the
// failure recorded on the row.

// jellyfinServer is a fake Jellyfin that records the query of every /Items
// request and answers from items (filtered by MinDateLastSaved when the caller
// sent one, as the real server does).
type jellyfinServer struct {
	items    []jellyfinItem
	requests atomic.Int32
	last     atomic.Value // *url.Values of the last /Items request
	fail     func(attempt int32) int
}

func newJellyfinServer(t *testing.T, s *jellyfinServer) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/Items/") {
			// Series lookups: nothing to contribute here.
			json.NewEncoder(w).Encode(jellyfinItem{})
			return
		}
		if r.URL.Path != "/Items" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		attempt := s.requests.Add(1)
		if s.fail != nil {
			if status := s.fail(attempt); status != 0 {
				w.WriteHeader(status)
				return
			}
		}
		q := r.URL.Query()
		s.last.Store(q)
		json.NewEncoder(w).Encode(jellyfinItemsResponse{Items: s.items, TotalRecordCount: len(s.items)})
	}))
	t.Cleanup(srv.Close)
	return srv
}

// lastQuery is the query of the most recent /Items request.
func (s *jellyfinServer) lastQuery() string {
	v, _ := s.last.Load().(map[string][]string)
	if v == nil {
		return ""
	}
	return fmt.Sprintf("%v", v)
}

// TestSweepIsIncrementalAfterAFullOne proves the second sweep of a source that
// has both watermarks only asks for what changed, and asks from just before its
// last success (the overlap keeps an item saved mid-sweep from being missed).
func TestSweepIsIncrementalAfterAFullOne(t *testing.T) {
	db := newTestDB(t)
	var got []string
	jf := &jellyfinServer{items: []jellyfinItem{
		{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000},
	}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = append(got, r.URL.RawQuery)
		json.NewEncoder(w).Encode(jellyfinItemsResponse{Items: jf.items, TotalRecordCount: len(jf.items)})
	}))
	defer srv.Close()

	ms := seedJellyfinSource(t, db, "src-inc", srv.URL, "token")
	s := newSyncer(db)

	first, err := s.SyncOne(context.Background(), ms)
	if err != nil {
		t.Fatalf("SyncOne (first): %v", err)
	}
	if first.Mode != "full" {
		t.Fatalf("first sweep mode = %q, want full (a source with no watermark)", first.Mode)
	}
	if strings.Contains(got[0], "MinDateLastSaved") {
		t.Errorf("first sweep sent MinDateLastSaved: %s", got[0])
	}

	second, err := s.SyncOne(context.Background(), ms)
	if err != nil {
		t.Fatalf("SyncOne (second): %v", err)
	}
	if second.Mode != "incremental" {
		t.Fatalf("second sweep mode = %q, want incremental", second.Mode)
	}
	if !strings.Contains(got[1], "MinDateLastSaved") {
		t.Fatalf("second sweep query = %s, want a MinDateLastSaved filter", got[1])
	}

	// The filter reaches back exactly incrementalOverlap from the last success.
	var lastSynced int64
	var rows []int64
	if err := db.Query(context.Background(), &rows, "SELECT last_synced_at FROM media_source WHERE id = ?", ms.ID); err != nil || len(rows) != 1 {
		t.Fatalf("read last_synced_at: %v / %v", rows, err)
	}
	lastSynced = rows[0]
	want := time.UnixMilli(lastSynced - incrementalOverlap.Milliseconds()).UTC().Format(time.RFC3339)
	if !strings.Contains(unescapeQuery(got[1]), "MinDateLastSaved="+want) {
		t.Errorf("second sweep query = %s, want MinDateLastSaved=%s", unescapeQuery(got[1]), want)
	}
}

// TestFullSweepIsDueAfterTheInterval proves the cadence that finds deletions:
// an old last_full_sync_at makes the next sweep full even with both watermarks
// set.
func TestFullSweepIsDueAfterTheInterval(t *testing.T) {
	db := newTestDB(t)
	jf := &jellyfinServer{items: []jellyfinItem{
		{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000},
	}}
	srv := newJellyfinServer(t, jf)
	ms := seedJellyfinSource(t, db, "src-due", srv.URL, "token")
	s := newSyncer(db)
	if _, err := s.SyncOne(context.Background(), ms); err != nil {
		t.Fatalf("SyncOne (first): %v", err)
	}

	// Not due yet.
	if res, err := s.SyncOne(context.Background(), ms); err != nil || res.Mode != "incremental" {
		t.Fatalf("second sweep = %+v / %v, want incremental", res, err)
	}

	// Six hours and a minute since the last full sweep: due again.
	stale := time.Now().Add(-fullSweepInterval - time.Minute).UnixMilli()
	if err := db.Exec(context.Background(), "UPDATE media_source SET last_full_sync_at = ? WHERE id = ?", stale, ms.ID); err != nil {
		t.Fatalf("age the full sweep: %v", err)
	}
	res, err := s.SyncOne(context.Background(), ms)
	if err != nil {
		t.Fatalf("SyncOne (due): %v", err)
	}
	if res.Mode != "full" {
		t.Errorf("sweep mode = %q, want full once the cadence expired", res.Mode)
	}
}

// TestPageRetryRecoversFromTransientFailures proves one bad answer does not
// abort a whole sweep any more: a 503 and a 500 first, then the truth.
func TestPageRetryRecoversFromTransientFailures(t *testing.T) {
	shortenRetryDelay(t)
	db := newTestDB(t)
	jf := &jellyfinServer{
		items: []jellyfinItem{{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000}},
		fail:  func(attempt int32) int { return map[int32]int{1: 503, 2: 500}[attempt] },
	}
	srv := newJellyfinServer(t, jf)
	ms := seedJellyfinSource(t, db, "src-retry", srv.URL, "token")

	res, err := newSyncer(db).SyncOne(context.Background(), ms)
	if err != nil {
		t.Fatalf("SyncOne: %v", err)
	}
	if res.ItemsUpserted != 1 {
		t.Errorf("ItemsUpserted = %d, want 1 after two transient failures", res.ItemsUpserted)
	}
	if attempts := jf.requests.Load(); attempts != 3 {
		t.Errorf("requests = %d, want 3 (two failures then success)", attempts)
	}
}

// TestPageRetryGivesUpAndNamesThePage proves the message says WHICH page and
// how many attempts, which "context deadline exceeded" never did.
func TestPageRetryGivesUpAndNamesThePage(t *testing.T) {
	shortenRetryDelay(t)
	db := newTestDB(t)
	jf := &jellyfinServer{
		items: []jellyfinItem{{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000}},
		fail:  func(int32) int { return 500 },
	}
	srv := newJellyfinServer(t, jf)
	ms := seedJellyfinSource(t, db, "src-giveup", srv.URL, "token")

	_, err := newSyncer(db).SyncOne(context.Background(), ms)
	if err == nil {
		t.Fatal("SyncOne succeeded against a server that always fails")
	}
	msg := err.Error()
	if !strings.Contains(msg, "page 1 (StartIndex 0)") || !strings.Contains(msg, "status 500") {
		t.Errorf("error = %q, want the page and the status", msg)
	}
	if attempts := jf.requests.Load(); attempts != pageAttempts {
		t.Errorf("requests = %d, want %d", attempts, pageAttempts)
	}
}

// TestAuthFailureIsNotRetried proves a rejected key fails at once: retrying a
// 401 three times would only delay the message the operator has to act on.
func TestAuthFailureIsNotRetried(t *testing.T) {
	db := newTestDB(t)
	jf := &jellyfinServer{
		items: []jellyfinItem{{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000}},
		fail:  func(int32) int { return 401 },
	}
	srv := newJellyfinServer(t, jf)
	ms := seedJellyfinSource(t, db, "src-401", srv.URL, "token")

	_, err := newSyncer(db).SyncOne(context.Background(), ms)
	if err == nil {
		t.Fatal("SyncOne succeeded with a rejected key")
	}
	if !strings.Contains(err.Error(), "check the API key") {
		t.Errorf("error = %q, want the actionable auth message", err)
	}
	if attempts := jf.requests.Load(); attempts != 1 {
		t.Errorf("requests = %d, want 1", attempts)
	}
}

// TestSyncRecordsTheFailureOnTheRow is the visibility half of issue #115: the
// reason a periodic sweep failed is on the row, not only in the log.
func TestSyncRecordsTheFailureOnTheRow(t *testing.T) {
	shortenRetryDelay(t)
	db := newTestDB(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer srv.Close()

	ms := seedJellyfinSource(t, db, "src-err", srv.URL, "token")
	if _, err := newSyncer(db).SyncOne(context.Background(), ms); err == nil {
		t.Fatal("SyncOne succeeded against a failing server")
	}

	var rows []struct {
		LastSyncError     *string
		LastSyncStartedAt *int64
		LastSyncedAt      *int64
	}
	if err := db.Query(context.Background(), &rows,
		"SELECT last_sync_error, last_sync_started_at, last_synced_at FROM media_source WHERE id = ?", ms.ID,
	); err != nil || len(rows) != 1 {
		t.Fatalf("read the row: %v / %v", rows, err)
	}
	row := rows[0]
	if row.LastSyncError == nil || !strings.Contains(*row.LastSyncError, "status 500") {
		t.Errorf("last_sync_error = %v, want the reason", row.LastSyncError)
	}
	if row.LastSyncStartedAt == nil {
		t.Error("last_sync_started_at = nil, want the attempt recorded")
	}
	if row.LastSyncedAt != nil {
		t.Error("last_synced_at set by a failed sweep, want it untouched")
	}
}

// TestApplyIsAtomic proves the apply lands whole or not at all: before this the
// failure left a catalog that was neither the old one nor the new one.
func TestApplyIsAtomic(t *testing.T) {
	db := newTestDB(t)
	ms := seedJellyfinSource(t, db, "src-atomic", "http://unused", "token")
	s := newSyncer(db)

	good := catalogsync.Item{ExternalID: "a", Kind: domain.CatalogMovie, Title: "A", DurationMs: 1000}
	if _, err := s.apply(context.Background(), ms, []catalogsync.Item{good}, scopeFull, newSweepBudget(0)); err != nil {
		t.Fatalf("apply (seed): %v", err)
	}

	// The second item violates catalog_item's kind CHECK, so the whole
	// transaction must roll back — including the update of the first item.
	bad := catalogsync.Item{ExternalID: "a", Kind: "bogus", Title: "A changed", DurationMs: 2000}
	if _, err := s.apply(context.Background(), ms, []catalogsync.Item{bad}, scopeFull, newSweepBudget(0)); err == nil {
		t.Fatal("apply accepted an invalid kind")
	}

	var rows []struct {
		Title string
	}
	if err := db.Query(context.Background(), &rows, "SELECT title FROM catalog_item WHERE media_source_id = ?", ms.ID); err != nil {
		t.Fatalf("read catalog_item: %v", err)
	}
	if len(rows) != 1 || rows[0].Title != "A" {
		t.Errorf("catalog after the failed apply = %+v, want the original row only", rows)
	}
}

// TestBudgetGrowsWithTheCatalog pins the derivation: a small library keeps the
// floor, a large one gets a budget in proportion to its page count.
func TestBudgetGrowsWithTheCatalog(t *testing.T) {
	small := newSweepBudget(0)
	small.pageSeen(10, 100) // one page
	if small.limit != sweepFloor {
		t.Errorf("small library budget = %s, want the %s floor", small.limit, sweepFloor)
	}

	large := newSweepBudget(0)
	large.pageSeen(200, 15_400) // 77 pages
	want := time.Duration(pagesFor(15_400)) * perPageBudget
	if large.limit != want {
		t.Errorf("large library budget = %s, want %s", large.limit, want)
	}
	if large.totalPages != 77 {
		t.Errorf("totalPages = %d, want 77", large.totalPages)
	}

	fixed := newSweepBudget(20 * time.Minute)
	fixed.pageSeen(200, 15_400)
	if fixed.limit != 20*time.Minute {
		t.Errorf("fixed budget = %s, want it unchanged by the catalog size", fixed.limit)
	}
}

// TestBudgetErrorSaysWhichPhaseAndHowFar is the other half of the message the
// old code could not produce.
func TestBudgetErrorSaysWhichPhaseAndHowFar(t *testing.T) {
	b := newSweepBudget(time.Minute)
	b.pageSeen(200, 15_400)
	listing := b.spent("listing").Error()
	for _, want := range []string{"sweep budget 1m0s", "while listing", "1/77 pages", "200/15400 items"} {
		if !strings.Contains(listing, want) {
			t.Errorf("listing error = %q, want it to contain %q", listing, want)
		}
	}

	applying := b.spent("applying").Error()
	for _, want := range []string{"while applying", "200 items", "1/77 pages"} {
		if !strings.Contains(applying, want) {
			t.Errorf("applying error = %q, want it to contain %q", applying, want)
		}
	}
}

// TestFetchAllItemsStopsWhenTheBudgetIsSpent proves an expired budget is
// reported as such, not as whatever transport error it happened to cause.
func TestFetchAllItemsStopsWhenTheBudgetIsSpent(t *testing.T) {
	jf := &jellyfinServer{items: []jellyfinItem{{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 1}}}
	srv := newJellyfinServer(t, jf)
	spent := newSweepBudget(time.Nanosecond)
	time.Sleep(time.Millisecond)
	_, err := fetchAllItems(context.Background(), srv.Client(), srv.URL, "token", nil, spent)
	if err == nil {
		t.Fatal("fetchAllItems succeeded with a spent budget")
	}
	var budgetErr *BudgetError
	if !asBudgetError(err, &budgetErr) {
		t.Fatalf("error = %v (%T), want *BudgetError", err, err)
	}
	if budgetErr.Phase != "listing" {
		t.Errorf("phase = %q, want listing", budgetErr.Phase)
	}
}

// asBudgetError is errors.As spelled out, so the test reads without importing
// errors just for one call.
func asBudgetError(err error, target **BudgetError) bool {
	for err != nil {
		if be, ok := err.(*BudgetError); ok { //nolint:errorlint // unwrapping below
			*target = be
			return true
		}
		u, ok := err.(interface{ Unwrap() error }) //nolint:errorlint
		if !ok {
			return false
		}
		err = u.Unwrap()
	}
	return false
}

// TestSweepTimeoutFromEnv covers the escape hatch: a valid duration is used, a
// typo is ignored instead of turning every sweep into an instant failure.
func TestSweepTimeoutFromEnv(t *testing.T) {
	t.Setenv("PLAYHEADTV_PULLSYNC_TIMEOUT", "20m")
	if got := sweepTimeoutFromEnv(); got != 20*time.Minute {
		t.Errorf("sweepTimeoutFromEnv = %s, want 20m", got)
	}

	t.Setenv("PLAYHEADTV_PULLSYNC_TIMEOUT", "banana")
	if got := sweepTimeoutFromEnv(); got != 0 {
		t.Errorf("sweepTimeoutFromEnv = %s, want 0 (derived) for an unparsable value", got)
	}

	t.Setenv("PLAYHEADTV_PULLSYNC_TIMEOUT", "-5m")
	if got := sweepTimeoutFromEnv(); got != 0 {
		t.Errorf("sweepTimeoutFromEnv = %s, want 0 (derived) for a negative value", got)
	}

	t.Setenv("PLAYHEADTV_PULLSYNC_TIMEOUT", "")
	if got := sweepTimeoutFromEnv(); got != 0 {
		t.Errorf("sweepTimeoutFromEnv = %s, want 0 (derived) when unset", got)
	}
}

// shortenRetryDelay keeps the retry tests fast: the backoff itself is not what
// they assert, the number of attempts and the message are.
func shortenRetryDelay(t *testing.T) {
	t.Helper()
	original := pageRetryDelay
	pageRetryDelay = time.Millisecond
	t.Cleanup(func() { pageRetryDelay = original })
}

// unescapeQuery turns the escaped RawQuery of a test request back into the form
// an assertion can read.
func unescapeQuery(raw string) string {
	return strings.NewReplacer("%3A", ":", "%2C", ",", "%2B", "+", "%40", "@").Replace(raw)
}

// TestSweepLogSaysWhatItListed pins the diagnostic line #115 needed: what the
// sweep asked the remote for, what came back, and whether the filter reduced
// anything. Before it, telling a working incremental sweep from a remote that
// ignores the filter meant timing the run and counting rows afterwards.
func TestSweepLogSaysWhatItListed(t *testing.T) {
	var buf bytes.Buffer
	log.SetOutput(&buf)
	t.Cleanup(func() { log.SetOutput(os.Stderr) })

	db := newTestDB(t)
	jf := &jellyfinServer{items: []jellyfinItem{
		{Id: "m1", Name: "One", Type: "Movie", RunTimeTicks: 60_000_000_000},
	}}
	srv := newJellyfinServer(t, jf)
	ms := seedJellyfinSource(t, db, "src-log", srv.URL, "token")
	s := newSyncer(db)

	if _, err := s.SyncOne(context.Background(), ms); err != nil {
		t.Fatalf("SyncOne (full): %v", err)
	}
	fullLine := buf.String()
	if !strings.Contains(fullLine, "full sweep asked for the whole catalog and listed 1 item(s)") {
		t.Errorf("log = %q, want the full sweep line", fullLine)
	}
	if strings.Contains(fullLine, "ignored the filter") {
		t.Error("a full sweep claimed the remote ignored the filter")
	}

	// This fake server answers the whole library whatever the query says, which
	// is what a real one did in production: the line must say so.
	buf.Reset()
	if _, err := s.SyncOne(context.Background(), ms); err != nil {
		t.Fatalf("SyncOne (incremental): %v", err)
	}
	incLine := buf.String()
	if !strings.Contains(incLine, "incremental sweep asked for everything saved since") {
		t.Errorf("log = %q, want the incremental sweep line", incLine)
	}
	if !strings.Contains(incLine, "the remote ignored the filter") {
		t.Errorf("log = %q, want the note that the filter reduced nothing", incLine)
	}
}
