package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

func btBody(poolID string, steps ...string) string {
	return fmt.Sprintf(`{"scope_type":"channel","scope_id":"chan-1","kind":"midroll","name":"Break","position":2,"steps":[%s]}`, strings.Join(steps, ","))
}

func btStep(kind, poolID, extra string) string {
	if extra != "" {
		extra = "," + extra
	}
	return fmt.Sprintf(`{"step_type":%q,"filler_pool_id":%q,"selection_strategy":"sequential"%s}`, kind, poolID, extra)
}

// withWindow builds a channel template body with a daypart window; a nil half is
// left out of the JSON.
func withWindow(start, end *string, steps ...string) string {
	window := ""
	if start != nil {
		window += fmt.Sprintf(`,"window_start_local":%q`, *start)
	}
	if end != nil {
		window += fmt.Sprintf(`,"window_end_local":%q`, *end)
	}
	return fmt.Sprintf(`{"scope_type":"channel","scope_id":"c","kind":"midroll"%s,"steps":[%s]}`, window, strings.Join(steps, ","))
}

func TestBreakTemplatesCRUD(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/filler-pools", `{"name":"Bumpers"}`)
	var pool domain.FillerPool
	json.Unmarshal(rec.Body.Bytes(), &pool)

	body := btBody(pool.ID, btStep("single", pool.ID, ""), btStep("fill", pool.ID, `"target_ms":240000,"max_fit_attempts":3`), btStep("single", pool.ID, ""))
	rec = doRequest(t, mux, "POST", "/break-templates", body)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var bt domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &bt)
	if bt.Scope != domain.ScopeChannel || bt.Kind != domain.FillerMidRoll || bt.Position != 2 || bt.Name != "Break" || len(bt.Steps) != 3 {
		t.Fatalf("unexpected template: %+v", bt)
	}
	if s := bt.Steps[1]; s.StepType != domain.BreakStepFill || s.TargetMs != 240000 || s.MaxFitAttempts != 3 || s.Position != 1 {
		t.Fatalf("unexpected fill step: %+v", s)
	}
	if s := bt.Steps[0]; s.StepType != domain.BreakStepSingle || s.TargetMs != 0 || s.MaxFitAttempts != 1 {
		t.Fatalf("unexpected single step: %+v", s)
	}

	rec = doRequest(t, mux, "GET", "/break-templates", "")
	var list []domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &list)
	if len(list) != 1 || len(list[0].Steps) != 3 {
		t.Fatalf("list: %s", rec.Body.String())
	}
	if rec = doRequest(t, mux, "GET", "/break-templates/"+bt.ID, ""); rec.Code != http.StatusOK {
		t.Fatalf("get: status = %d", rec.Code)
	}

	// PUT replaces the whole template, steps included.
	put := `{"scope_type":"block","scope_id":"block-1","kind":"preroll","steps":[` + btStep("fill", pool.ID, `"target_ms":60000`) + `]}`
	rec = doRequest(t, mux, "PUT", "/break-templates/"+bt.ID, put)
	if rec.Code != http.StatusOK {
		t.Fatalf("update: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var updated domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &updated)
	if updated.Scope != domain.ScopeBlock || updated.Kind != domain.FillerPreRoll || len(updated.Steps) != 1 || updated.Steps[0].TargetMs != 60000 {
		t.Fatalf("unexpected updated template: %+v", updated)
	}

	if rec = doRequest(t, mux, "PUT", "/break-templates/nope", put); rec.Code != http.StatusNotFound {
		t.Fatalf("update unknown: status = %d, want 404", rec.Code)
	}

	// The pool is referenced by a step: it cannot be deleted from under it.
	if rec = doRequest(t, mux, "DELETE", "/filler-pools/"+pool.ID, ""); rec.Code == http.StatusNoContent {
		t.Fatalf("deleting a pool used by a template succeeded")
	}

	if rec = doRequest(t, mux, "DELETE", "/break-templates/"+bt.ID, ""); rec.Code != http.StatusNoContent {
		t.Fatalf("delete: status = %d", rec.Code)
	}
	if rec = doRequest(t, mux, "GET", "/break-templates/"+bt.ID, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("get after delete: status = %d, want 404", rec.Code)
	}
	if rec = doRequest(t, mux, "DELETE", "/break-templates/"+bt.ID, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("delete twice: status = %d, want 404", rec.Code)
	}
}

func TestBreakTemplatesCascadeSteps(t *testing.T) {
	db, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/filler-pools", `{"name":"Bumpers"}`)
	var pool domain.FillerPool
	json.Unmarshal(rec.Body.Bytes(), &pool)
	rec = doRequest(t, mux, "POST", "/break-templates", btBody(pool.ID, btStep("single", pool.ID, "")))
	var bt domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &bt)
	doRequest(t, mux, "DELETE", "/break-templates/"+bt.ID, "")
	var n []int
	if err := db.Query(t.Context(), &n, "SELECT COUNT(*) FROM break_template_step"); err != nil || len(n) != 1 || n[0] != 0 {
		t.Fatalf("steps left after deleting the template: %v (err %v)", n, err)
	}
}

func TestBreakTemplatesValidation(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/filler-pools", `{"name":"Bumpers"}`)
	var pool domain.FillerPool
	json.Unmarshal(rec.Body.Bytes(), &pool)
	single := btStep("single", pool.ID, "")

	many := make([]string, domain.MaxBreakSteps+1)
	for i := range many {
		many[i] = single
	}
	at := func(scope, kind, steps string) string {
		return fmt.Sprintf(`{"scope_type":%q,"scope_id":"c","kind":%q,"steps":[%s]}`, scope, kind, steps)
	}
	tests := []struct {
		name string
		body string
	}{
		{"invalid json", `{`},
		{"bad scope", at("tenant", "midroll", single)},
		{"missing scope id", `{"scope_type":"channel","kind":"midroll","steps":[` + single + `]}`},
		{"tail is not a boundary kind", at("channel", "tail", single)},
		{"fallback is not a boundary kind", at("channel", "fallback", single)},
		{"no steps", at("channel", "midroll", "")},
		{"too many steps", at("channel", "midroll", strings.Join(many, ","))},
		{"bad step type", at("channel", "midroll", btStep("loop", pool.ID, ""))},
		{"missing pool", at("channel", "midroll", `{"step_type":"single","selection_strategy":"random"}`)},
		{"unknown pool", at("channel", "midroll", btStep("single", "no-such-pool", ""))},
		{"bad selection", at("channel", "midroll", `{"step_type":"single","filler_pool_id":"`+pool.ID+`","selection_strategy":"best"}`)},
		{"fill without target", at("channel", "midroll", btStep("fill", pool.ID, ""))},
		{"fill target too long", at("channel", "midroll", btStep("fill", pool.ID, `"target_ms":3600001`))},
		{"fill target negative", at("channel", "midroll", btStep("fill", pool.ID, `"target_ms":-5`))},
		{"fill attempts too many", at("channel", "midroll", btStep("fill", pool.ID, `"target_ms":1000,"max_fit_attempts":21`))},
		{"fill attempts negative", at("channel", "midroll", btStep("fill", pool.ID, `"target_ms":1000,"max_fit_attempts":-1`))},
		{"single with a target", at("channel", "midroll", btStep("single", pool.ID, `"target_ms":1000`))},
		{"name too long", `{"scope_type":"channel","scope_id":"c","kind":"midroll","name":"` + strings.Repeat("x", 101) + `","steps":[` + single + `]}`},
		// Daypart windows (issue #121): both halves or neither, HH:MM, and a
		// start different from the end.
		{"window start only", withWindow(strPtr("21:00"), nil, single)},
		{"window end only", withWindow(nil, strPtr("01:00"), single)},
		{"window start not HH:MM", withWindow(strPtr("9:00"), strPtr("01:00"), single)},
		{"window end not HH:MM", withWindow(strPtr("21:00"), strPtr("1:00"), single)},
		{"window start equals end", withWindow(strPtr("21:00"), strPtr("21:00"), single)},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if rec := doRequest(t, mux, "POST", "/break-templates", tc.body); rec.Code != http.StatusBadRequest {
				t.Fatalf("status = %d, want 400 (body %s)", rec.Code, rec.Body.String())
			}
		})
	}
	// The bounds themselves are accepted.
	ok := make([]string, domain.MaxBreakSteps)
	for i := range ok {
		ok[i] = btStep("fill", pool.ID, `"target_ms":3600000,"max_fit_attempts":20`)
	}
	if rec := doRequest(t, mux, "POST", "/break-templates", at("channel", "postroll", strings.Join(ok, ","))); rec.Code != http.StatusCreated {
		t.Fatalf("limits: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	// A window that wraps over midnight is the point of the feature, so it is
	// accepted, stored and served back.
	rec = doRequest(t, mux, "POST", "/break-templates", withWindow(strPtr("21:00"), strPtr("01:00"), single))
	if rec.Code != http.StatusCreated {
		t.Fatalf("wrapping window: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var windowed domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &windowed)
	if windowed.WindowStartLocal == nil || *windowed.WindowStartLocal != "21:00" || windowed.WindowEndLocal == nil || *windowed.WindowEndLocal != "01:00" {
		t.Fatalf("windowed template = %+v, want a 21:00-01:00 window", windowed)
	}
	// Omitting both fields on a PUT clears the window.
	rec = doRequest(t, mux, "PUT", "/break-templates/"+windowed.ID, at("channel", "midroll", single))
	if rec.Code != http.StatusOK {
		t.Fatalf("clear window: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	json.Unmarshal(rec.Body.Bytes(), &windowed)
	if windowed.WindowStartLocal != nil || windowed.WindowEndLocal != nil {
		t.Fatalf("window after clearing = %v-%v, want none", windowed.WindowStartLocal, windowed.WindowEndLocal)
	}
}

// The series filter of a break template (issue #163): trimmed, deduplicated,
// stored on the row and read back, and an empty one is an empty list rather than
// null so the client never has to tell "no filter" from "missing".
func TestBreakTemplatesSubjectSeries(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/filler-pools", `{"name":"Bumpers"}`)
	var pool domain.FillerPool
	json.Unmarshal(rec.Body.Bytes(), &pool)

	body := `{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_series":["Power Rangers"," power rangers ","Dexter"],"steps":[` +
		btStep("single", pool.ID, "") + `]}`
	rec = doRequest(t, mux, "POST", "/break-templates", body)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var bt domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &bt)
	if len(bt.SubjectSeries) != 2 || bt.SubjectSeries[0] != "Power Rangers" || bt.SubjectSeries[1] != "Dexter" {
		t.Fatalf("subject_series = %v, want [Power Rangers Dexter]", bt.SubjectSeries)
	}
	// It survives a round trip through the row, not just the response.
	rec = doRequest(t, mux, "GET", "/break-templates/"+bt.ID, "")
	var got domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &got)
	if len(got.SubjectSeries) != 2 || got.SubjectSeries[1] != "Dexter" {
		t.Fatalf("subject_series after GET = %v", got.SubjectSeries)
	}

	// A template with no filter reads back as an empty list.
	rec = doRequest(t, mux, "POST", "/break-templates", `{"scope_type":"channel","scope_id":"c","kind":"preroll","steps":[`+btStep("single", pool.ID, "")+`]}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create unfiltered: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), `"subject_series":null`) {
		t.Fatalf("an unfiltered template serialized its subject as null: %s", rec.Body.String())
	}

	// More series than the limit names is refused.
	many := make([]string, domain.MaxBreakSubjectSeries+1)
	for i := range many {
		many[i] = fmt.Sprintf(`"Show %d"`, i)
	}
	rec = doRequest(t, mux, "POST", "/break-templates",
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_series":[`+strings.Join(many, ",")+`],"steps":[`+btStep("single", pool.ID, "")+`]}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("too many series: status = %d, want 400 (body %s)", rec.Code, rec.Body.String())
	}
}

// SubjectOn (issue #165): which programme at the boundary the series filter
// reads. It defaults to the ended side — the behaviour of every row written
// before the column — and a side without a subject is refused instead of being
// stored as a field that does nothing.
func TestBreakTemplatesSubjectOn(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "POST", "/filler-pools", `{"name":"Bumpers"}`)
	var pool domain.FillerPool
	json.Unmarshal(rec.Body.Bytes(), &pool)
	steps := btStep("single", pool.ID, "")

	rec = doRequest(t, mux, "POST", "/break-templates",
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_series":["Power Rangers"],"subject_on":"next","steps":[`+steps+`]}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create next: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var bt domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &bt)
	if bt.SubjectOn != domain.SubjectOnNext {
		t.Fatalf("subject_on = %q, want next", bt.SubjectOn)
	}
	rec = doRequest(t, mux, "GET", "/break-templates/"+bt.ID, "")
	var got domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &got)
	if got.SubjectOn != domain.SubjectOnNext {
		t.Fatalf("subject_on after GET = %q, want next", got.SubjectOn)
	}

	// Omitted: the row reads and serves the ended side.
	rec = doRequest(t, mux, "POST", "/break-templates",
		`{"scope_type":"channel","scope_id":"c","kind":"preroll","subject_series":["Dexter"],"steps":[`+steps+`]}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create default: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var dflt domain.BreakTemplate
	json.Unmarshal(rec.Body.Bytes(), &dflt)
	if dflt.SubjectOn != domain.SubjectOnEnded {
		t.Fatalf("default subject_on = %q, want ended", dflt.SubjectOn)
	}

	// An unknown side is a 400.
	rec = doRequest(t, mux, "POST", "/break-templates",
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_series":["Dexter"],"subject_on":"before","steps":[`+steps+`]}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("bad subject_on: status = %d, want 400 (body %s)", rec.Code, rec.Body.String())
	}

	// A side without a subject is a 400, not a stored no-op.
	rec = doRequest(t, mux, "POST", "/break-templates",
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_on":"next","steps":[`+steps+`]}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("subject_on without series: status = %d, want 400 (body %s)", rec.Code, rec.Body.String())
	}

	// A PUT replaces it, and dropping the series while keeping the side is
	// refused for the same reason.
	rec = doRequest(t, mux, "PUT", "/break-templates/"+bt.ID,
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_series":["Dexter"],"subject_on":"ended","steps":[`+steps+`]}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("replace: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	json.Unmarshal(rec.Body.Bytes(), &got)
	if got.SubjectOn != domain.SubjectOnEnded {
		t.Fatalf("subject_on after PUT = %q, want ended", got.SubjectOn)
	}
	rec = doRequest(t, mux, "PUT", "/break-templates/"+bt.ID,
		`{"scope_type":"channel","scope_id":"c","kind":"midroll","subject_on":"next","steps":[`+steps+`]}`)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("replace without series: status = %d, want 400 (body %s)", rec.Code, rec.Body.String())
	}
}
