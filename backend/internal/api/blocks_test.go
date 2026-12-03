package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// seedCatalogItem inserts a media_source + catalog_item directly, bypassing
// the API, so scheduling-table tests have a valid catalog_item_id FK target
// without going through a probe/catalog-sync round trip.
func seedCatalogItem(t *testing.T, db storage.DB, id string) string {
	t.Helper()
	ctx := context.Background()
	msID := "ms-" + id
	now := time.Now().UnixMilli()
	if err := db.Exec(ctx,
		`INSERT INTO media_source (id, tenant_id, type, name, sync_mode, created_at, updated_at)
		 VALUES (?, ?, 'local_folder', 'seed', 'push', ?, ?)`,
		msID, DefaultTenantID, now, now,
	); err != nil {
		t.Fatalf("seed media_source: %v", err)
	}
	itemID := "ci-" + id
	if err := db.Exec(ctx,
		`INSERT INTO catalog_item (id, tenant_id, media_source_id, external_id, kind, title, duration_ms, synced_at)
		 VALUES (?, ?, ?, ?, 'movie', ?, 1000, ?)`,
		itemID, DefaultTenantID, msID, "ext-"+id, "Item "+id, now,
	); err != nil {
		t.Fatalf("seed catalog_item: %v", err)
	}
	return itemID
}

func TestBlocksCRUD(t *testing.T) {
	_, mux := newTestDB(t)

	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Sitcom Night"}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)

	rec = doRequest(t, mux, "GET", "/blocks", "")
	var list []domain.Block
	json.Unmarshal(rec.Body.Bytes(), &list)
	if len(list) != 1 {
		t.Fatalf("list length = %d, want 1", len(list))
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("get: status = %d", rec.Code)
	}

	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Sitcom Night HD"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var updated domain.Block
	json.Unmarshal(rec.Body.Bytes(), &updated)
	if updated.Name != "Sitcom Night HD" {
		t.Errorf("Name = %q, want Sitcom Night HD", updated.Name)
	}

	rec = doRequest(t, mux, "DELETE", "/blocks/"+block.ID, "")
	if rec.Code != http.StatusNoContent {
		t.Fatalf("delete: status = %d", rec.Code)
	}
	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID, "")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("get after delete: status = %d, want 404", rec.Code)
	}
}

func TestBlockNotFound(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "GET", "/blocks/nope", "")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d, want 404", rec.Code)
	}
}

func TestBlockMissingName(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/blocks", `{}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400", rec.Code)
	}
}

func TestBlockItems(t *testing.T) {
	db, mux := newTestDB(t)

	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Block A"}`)
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)

	item1 := seedCatalogItem(t, db, "1")
	item2 := seedCatalogItem(t, db, "2")

	rec = doRequest(t, mux, "POST", "/blocks/"+block.ID+"/items", fmt.Sprintf(`{"catalog_item_id":%q}`, item1))
	if rec.Code != http.StatusCreated {
		t.Fatalf("add item 1: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var bi1 domain.BlockItem
	json.Unmarshal(rec.Body.Bytes(), &bi1)
	if bi1.Position != 0 {
		t.Errorf("first item position = %d, want 0", bi1.Position)
	}

	rec = doRequest(t, mux, "POST", "/blocks/"+block.ID+"/items", fmt.Sprintf(`{"catalog_item_id":%q}`, item2))
	var bi2 domain.BlockItem
	json.Unmarshal(rec.Body.Bytes(), &bi2)
	if bi2.Position != 1 {
		t.Errorf("second item position = %d, want 1", bi2.Position)
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID+"/items", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("list items: status = %d", rec.Code)
	}
	var items []domain.BlockItem
	json.Unmarshal(rec.Body.Bytes(), &items)
	if len(items) != 2 || items[0].Position != 0 || items[1].Position != 1 {
		t.Fatalf("unexpected items order: %+v", items)
	}

	rec = doRequest(t, mux, "DELETE", "/blocks/"+block.ID+"/items/"+bi1.ID, "")
	if rec.Code != http.StatusNoContent {
		t.Fatalf("delete item: status = %d", rec.Code)
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID+"/items", "")
	json.Unmarshal(rec.Body.Bytes(), &items)
	if len(items) != 1 {
		t.Fatalf("items after delete = %d, want 1", len(items))
	}
}

func TestBlockItemInvalidCatalogItemFK(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Block A"}`)
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)

	rec = doRequest(t, mux, "POST", "/blocks/"+block.ID+"/items", `{"catalog_item_id":"does-not-exist"}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400, body = %s", rec.Code, rec.Body.String())
	}
}

// seedGenreBlockCatalogItem is seedCatalogItem plus a genres value, so
// dynamic block criteria tests have something to actually match against.
func seedGenreBlockCatalogItem(t *testing.T, db storage.DB, id, genres string) string {
	t.Helper()
	ctx := context.Background()
	msID := "ms-block-genre-" + id
	now := time.Now().UnixMilli()
	if err := db.Exec(ctx,
		`INSERT INTO media_source (id, tenant_id, type, name, sync_mode, created_at, updated_at)
		 VALUES (?, ?, 'local_folder', 'seed', 'push', ?, ?)`,
		msID, DefaultTenantID, now, now,
	); err != nil {
		t.Fatalf("seed media_source: %v", err)
	}
	itemID := "ci-block-genre-" + id
	if err := db.Exec(ctx,
		`INSERT INTO catalog_item (id, tenant_id, media_source_id, external_id, kind, title, duration_ms, synced_at, genres)
		 VALUES (?, ?, ?, ?, 'movie', ?, 1000, ?, ?)`,
		itemID, DefaultTenantID, msID, "ext-block-genre-"+id, "Item "+id, now, genres,
	); err != nil {
		t.Fatalf("seed catalog_item: %v", err)
	}
	// The genre field of a query reads the genre links, which a sync writes.
	if err := catalogsync.BackfillGenreLinks(ctx, db); err != nil {
		t.Fatalf("backfill genre links: %v", err)
	}
	return itemID
}

func TestBlockWithCriteriaPopulatesItems(t *testing.T) {
	db, mux := newTestDB(t)

	comedyItem := seedGenreBlockCatalogItem(t, db, "1", "Comedy")
	seedGenreBlockCatalogItem(t, db, "2", "Action") // shouldn't match

	rec := doRequest(t, mux, "POST", "/blocks",
		`{"name":"Comedy Channel","collection_id":"`+newCollection(t, mux, `{"version":1,"all":[{"field":"kind","op":"equals","value":"movie"},{"field":"genre","op":"equals","value":"Comedy"}]}`)+`"}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)
	if block.CollectionID == nil || !block.Dynamic {
		t.Fatal("block.CollectionID = nil, want set")
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID+"/items", "")
	var items []domain.BlockItem
	json.Unmarshal(rec.Body.Bytes(), &items)
	if len(items) != 1 || items[0].CatalogItemID != comedyItem {
		t.Fatalf("items = %+v, want exactly [%s]", items, comedyItem)
	}
}

func TestBlockWithCriteriaRejectsManualItemWrites(t *testing.T) {
	db, mux := newTestDB(t)
	item := seedGenreBlockCatalogItem(t, db, "1", "Comedy")

	rec := doRequest(t, mux, "POST", "/blocks",
		`{"name":"Comedy Channel","collection_id":"`+newCollection(t, mux, `{"version":1,"all":[{"field":"kind","op":"equals","value":"movie"},{"field":"genre","op":"equals","value":"Comedy"}]}`)+`"}`)
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)

	rec = doRequest(t, mux, "POST", "/blocks/"+block.ID+"/items", fmt.Sprintf(`{"catalog_item_id":%q}`, item))
	if rec.Code != http.StatusConflict {
		t.Fatalf("add item on dynamic block: status = %d, want 409, body = %s", rec.Code, rec.Body.String())
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID+"/items", "")
	var items []domain.BlockItem
	json.Unmarshal(rec.Body.Bytes(), &items)
	if len(items) != 1 {
		t.Fatalf("items = %d, want 1 (only from criteria)", len(items))
	}
	rec = doRequest(t, mux, "DELETE", "/blocks/"+block.ID+"/items/"+items[0].ID, "")
	if rec.Code != http.StatusConflict {
		t.Fatalf("delete item on dynamic block: status = %d, want 409, body = %s", rec.Code, rec.Body.String())
	}
}

// Inline criteria are gone: every write that still sends one is a 400 that
// points at collections, and an unknown collection id is a 400 too.
func TestBlockInlineCriteriaAndUnknownCollectionAreRejected(t *testing.T) {
	db, mux := newTestDB(t)

	for name, criteria := range invalidCriteria {
		rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Bad","criteria":`+criteria+`}`)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status = %d, want 400, body = %s", name, rec.Code, rec.Body.String())
		}
		rec = doRequest(t, mux, "PUT", "/blocks/does-not-matter", `{"name":"Bad","criteria":`+criteria+`}`)
		if rec.Code == http.StatusOK || rec.Code == http.StatusCreated {
			t.Errorf("%s: PUT accepted invalid criteria", name)
		}
	}
	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Bad","collection_id":"nope"}`)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("unknown collection: %d %s", rec.Code, rec.Body.String())
	}
	var n []int
	if err := db.Query(context.Background(), &n, "SELECT COUNT(*) FROM block"); err != nil || n[0] != 0 {
		t.Errorf("blocks after rejected writes = %v %v, want 0", n, err)
	}
}

// invalidCriteria are criteria values every write endpoint must reject with a
// 400: the legacy shape, unknown fields/operators, bad values, empty groups.
var invalidCriteria = map[string]string{
	"legacy shape":   `{"kind":"movie","genres":["Comedy"]}`,
	"legacy empty":   `{"kind":"movie"}`,
	"no version":     `{"all":[{"field":"kind","op":"equals","value":"movie"}]}`,
	"unknown field":  `{"version":1,"all":[{"field":"bogus","op":"equals","value":"x"}]}`,
	"bad operator":   `{"version":1,"all":[{"field":"year","op":"contains","value":"x"}]}`,
	"bad kind value": `{"version":1,"all":[{"field":"kind","op":"equals","value":"bogus"}]}`,
	"empty group":    `{"version":1,"all":[]}`,
	"not an object":  `"movie"`,
	"mixed group":    `{"version":1,"all":[{"field":"kind","op":"equals","value":"movie"}],"any":[{"field":"kind","op":"equals","value":"movie"}]}`,
}

// TestBlockUpdatePutRevertsToManual proves updateBlock's PUT-is-full-replace
// semantics: omitting collection_id on a previously dynamic block reverts it to
// manual (block_item stays as last resolved, but new writes are now allowed).
func TestBlockUpdatePutRevertsToManual(t *testing.T) {
	db, mux := newTestDB(t)
	item := seedGenreBlockCatalogItem(t, db, "1", "Comedy")

	rec := doRequest(t, mux, "POST", "/blocks",
		`{"name":"Comedy Channel","collection_id":"`+newCollection(t, mux, `{"version":1,"all":[{"field":"kind","op":"equals","value":"movie"},{"field":"genre","op":"equals","value":"Comedy"}]}`)+`"}`)
	var block domain.Block
	json.Unmarshal(rec.Body.Bytes(), &block)

	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Comedy Channel"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var updated domain.Block
	json.Unmarshal(rec.Body.Bytes(), &updated)
	if updated.CollectionID != nil || updated.Dynamic {
		t.Fatalf("updated = %+v, want manual after PUT omitted collection_id", updated)
	}

	// Now manual writes should be allowed again.
	rec = doRequest(t, mux, "POST", "/blocks/"+block.ID+"/items", fmt.Sprintf(`{"catalog_item_id":%q}`, item))
	if rec.Code != http.StatusCreated {
		t.Fatalf("add item after revert to manual: status = %d, body = %s", rec.Code, rec.Body.String())
	}
}

// A block that a schedule airs must say so before anyone presses Delete: the
// foreign key used to answer with a 500 and no way to find the schedule.
func TestBlockUsageAndDeleteGuard(t *testing.T) {
	_, mux := newTestDB(t)

	var block domain.Block
	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Sitcom Night"}`)
	json.Unmarshal(rec.Body.Bytes(), &block)

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID, "")
	json.Unmarshal(rec.Body.Bytes(), &block)
	if block.UsageItems != 0 || block.UsageSchedules != 0 {
		t.Fatalf("unused block: usage = %d/%d, want 0/0", block.UsageItems, block.UsageSchedules)
	}

	var schedule domain.Schedule
	rec = doRequest(t, mux, "POST", "/schedules", `{"name":"Weekday grid"}`)
	json.Unmarshal(rec.Body.Bytes(), &schedule)
	if rec = doRequest(t, mux, "POST", "/schedules/"+schedule.ID+"/items",
		`{"block_id":"`+block.ID+`","recurrence_type":"continuous"}`); rec.Code != http.StatusCreated {
		t.Fatalf("create item: status = %d, body = %s", rec.Code, rec.Body.String())
	}

	rec = doRequest(t, mux, "GET", "/blocks", "")
	var list []domain.Block
	json.Unmarshal(rec.Body.Bytes(), &list)
	if len(list) != 1 || list[0].UsageItems != 1 || list[0].UsageSchedules != 1 {
		t.Fatalf("list usage = %+v, want 1 item in 1 schedule", list)
	}

	rec = doRequest(t, mux, "DELETE", "/blocks/"+block.ID, "")
	if rec.Code != http.StatusConflict {
		t.Fatalf("delete in-use block: status = %d, want 409, body = %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "Weekday grid") {
		t.Fatalf("delete refusal must name the schedule: %s", rec.Body.String())
	}
}

// The tail policy is part of the block's stored settings (issue #108): a write
// keeps it, an omitted field keeps the stored one, an unknown value is a 400,
// and the retired 'cut' is refused with a message naming the retirement
// (issue #162) instead of being stored and silently ignored.
func TestBlockTailPolicyRoundTrip(t *testing.T) {
	_, mux := newTestDB(t)

	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Late Night","tail_policy":"skip"}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var block domain.Block
	if err := json.Unmarshal(rec.Body.Bytes(), &block); err != nil {
		t.Fatal(err)
	}
	if block.TailPolicy != domain.TailPolicySkip {
		t.Fatalf("got %q, want skip", block.TailPolicy)
	}
	// auto_fit is off unless the body asks for it (issue #162).
	if block.AutoFit {
		t.Fatalf("a new block came back with auto_fit on")
	}

	// A PUT that says nothing about the policy keeps what is stored, as
	// list_mode does.
	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var updated domain.Block
	if err := json.Unmarshal(rec.Body.Bytes(), &updated); err != nil {
		t.Fatal(err)
	}
	if updated.TailPolicy != domain.TailPolicySkip {
		t.Fatalf("the update lost the policy: %q", updated.TailPolicy)
	}

	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD","tail_policy":"trim"}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("unknown policy: status = %d, want 400", rec.Code)
	}

	// The retired policy is refused, and the message says why.
	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD","tail_policy":"cut"}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("retired policy: status = %d, want 400, body = %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "retired") {
		t.Fatalf("body = %s, want it to name the retirement", rec.Body.String())
	}

	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD","tail_policy":"filler","auto_fit":true}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("filler: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &updated); err != nil {
		t.Fatal(err)
	}
	if updated.TailPolicy != domain.TailPolicyFiller || !updated.AutoFit {
		t.Fatalf("got %q/auto_fit=%v, want filler with auto_fit on", updated.TailPolicy, updated.AutoFit)
	}
	// Omitted on the next PUT, it keeps the stored value, as include_specials
	// does.
	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD 2"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &updated); err != nil {
		t.Fatal(err)
	}
	if !updated.AutoFit {
		t.Fatalf("the update lost auto_fit")
	}
}

// A row stored before the column was retired still says 'cut': the API reports
// it as stored (so the editor can show what has to change) while the expansion
// reads it as filler, and the channel warnings carry the retirement once,
// naming the block (issue #162).
func TestBlockStoredCutIsReported(t *testing.T) {
	db, mux := newTestDB(t)

	rec := doRequest(t, mux, "POST", "/blocks", `{"name":"Late Night"}`)
	var block domain.Block
	if err := json.Unmarshal(rec.Body.Bytes(), &block); err != nil {
		t.Fatal(err)
	}
	if err := db.Exec(context.Background(), "UPDATE block SET tail_policy = 'cut' WHERE id = ?", block.ID); err != nil {
		t.Fatalf("store cut: %v", err)
	}

	rec = doRequest(t, mux, "GET", "/blocks/"+block.ID, "")
	var got domain.Block
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.TailPolicy != domain.TailPolicyCut {
		t.Fatalf("got %q, want the stored value so the editor can report it", got.TailPolicy)
	}
	if !got.TailPolicyRetired() || got.EffectiveTailPolicy() != domain.TailPolicyFiller {
		t.Fatalf("got retired=%v effective=%q", got.TailPolicyRetired(), got.EffectiveTailPolicy())
	}

	// Saving the block without mentioning the policy resolves it to filler, so
	// the edit is what clears the row.
	rec = doRequest(t, mux, "PUT", "/blocks/"+block.ID, `{"name":"Late Night HD"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.TailPolicy != domain.TailPolicyFiller {
		t.Fatalf("got %q, want the save to resolve the retired policy to filler", got.TailPolicy)
	}
}
