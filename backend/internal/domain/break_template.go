package domain

import (
	"strings"
	"time"
)

// BreakStepType says how one step of a BreakTemplate draws from its pool.
type BreakStepType string

const (
	// BreakStepSingle airs exactly one item of the pool.
	BreakStepSingle BreakStepType = "single"
	// BreakStepFill airs whole items of the pool until TargetMs is filled.
	BreakStepFill BreakStepType = "fill"
)

// Limits on a break template, validated on write by the API and MCP. They keep
// a full-window regeneration bounded: a template is expanded at every program
// boundary of an endless sequence.
const (
	MaxBreakSteps        = 10
	MaxBreakTargetMs     = int64(60 * 60 * 1000)
	MaxBreakTemplateName = 100
	// MaxBreakSubjectSeries bounds how many series one template may name
	// (issue #163). A template is resolved at every programme boundary, so the
	// list is walked twice at most per boundary.
	MaxBreakSubjectSeries = 20
	// MaxBreakSubjectLen bounds one series key, an external id or a title.
	MaxBreakSubjectLen = 200
)

// BreakTemplateStep is one step of a BreakTemplate, aired in Position order.
type BreakTemplateStep struct {
	ID              string            `json:"id"`
	BreakTemplateID string            `json:"break_template_id"`
	Position        int               `json:"position"`
	StepType        BreakStepType     `json:"step_type"`
	FillerPoolID    string            `json:"filler_pool_id"`
	Selection       SelectionStrategy `json:"selection_strategy"`
	// TargetMs ('fill' steps) is the length the step fills with whole items; it
	// is a fixed length chosen by the author, never derived from the slot. 0 for
	// a 'single' step.
	TargetMs int64 `json:"target_ms"`
	// MaxFitAttempts ('fill' steps): see FillerRule.MaxFitAttempts.
	MaxFitAttempts int `json:"max_fit_attempts"`
}

// BreakTemplate replaces the single item a preroll, midroll or postroll rule
// inserts at a program boundary with an ordered list of steps. It is scoped
// like a FillerRule (channel or block) and Kind names the boundary it attaches
// to. The entries it emits keep that kind (preroll/midroll/postroll), so the
// guide still hides them.
type BreakTemplate struct {
	ID       string      `json:"id"`
	TenantID string      `json:"tenant_id"`
	Scope    FillerScope `json:"scope_type"`
	ScopeID  string      `json:"scope_id"`
	Kind     FillerKind  `json:"kind"`
	Name     string      `json:"name"`
	// Position orders templates sharing Scope+Kind: the lowest wins.
	Position int `json:"position"`
	// WindowStartLocal/WindowEndLocal limit the template to a daypart:
	// "HH:MM" in the channel's timezone, both set or both nil (issue #121).
	// A template with no window always applies, which is every row written
	// before the columns existed.
	WindowStartLocal *string             `json:"window_start_local"`
	WindowEndLocal   *string             `json:"window_end_local"`
	CreatedAt        int64               `json:"created_at"`
	Steps            []BreakTemplateStep `json:"steps"`
	// SubjectSeries limits the template to boundaries whose programme belongs
	// to one of these series (issue #163): a catalog_item.series_external_id or
	// a series title, matched by SeriesRef.MatchesSeries. Empty (the zero value,
	// and what every row written before the column existed reads as) matches
	// every boundary. Within one scope level a template with a subject beats one
	// without, and only then does Position decide.
	SubjectSeries []string `json:"subject_series"`
}

// SeriesRef is the series identity of one catalogue item (issue #163): the
// external id the media source gives the series, when it gives one, and its
// title, which every source gives.
type SeriesRef struct {
	ExternalID string
	Title      string
}

// IsZero reports whether the ref names no series, which only unfiltered break
// templates match.
func (s SeriesRef) IsZero() bool { return s.ExternalID == "" && s.Title == "" }

// MatchesSeries reports whether the ref is the series key names: the external
// id, or the title compared trimmed and case-insensitively. An empty key
// matches nothing.
func (s SeriesRef) MatchesSeries(key string) bool {
	key = strings.TrimSpace(key)
	if key == "" {
		return false
	}
	if s.ExternalID != "" && key == s.ExternalID {
		return true
	}
	return s.Title != "" && strings.EqualFold(key, strings.TrimSpace(s.Title))
}

// HasSubject reports whether the template is limited to some series.
func (t BreakTemplate) HasSubject() bool { return len(t.SubjectSeries) > 0 }

// MatchesSubject reports whether the template applies to a boundary whose
// programme has the series identity ref. A template without a subject applies
// to every boundary.
func (t BreakTemplate) MatchesSubject(ref SeriesRef) bool {
	if !t.HasSubject() {
		return true
	}
	for _, key := range t.SubjectSeries {
		if ref.MatchesSeries(key) {
			return true
		}
	}
	return false
}

// HasWindow reports whether the template is limited to a daypart.
func (t BreakTemplate) HasWindow() bool { return t.WindowStartLocal != nil && t.WindowEndLocal != nil }

// WindowContains reports whether the instant at falls inside the template's
// daypart, read in loc (the channel's timezone). A template with no window
// contains every instant. The start is inclusive and the end exclusive, so
// 21:00-01:00 airs at 21:00 and stops at 01:00; a start later than the end
// wraps over midnight, which is what makes a night strand expressible.
//
// A window that cannot be read (written by something other than the API) does
// not hide the template: an unreadable window applies always, like no window.
func (t BreakTemplate) WindowContains(at time.Time, loc *time.Location) bool {
	if !t.HasWindow() {
		return true
	}
	start, ok := clockMinutes(*t.WindowStartLocal)
	if !ok {
		return true
	}
	end, ok := clockMinutes(*t.WindowEndLocal)
	if !ok || start == end {
		return true
	}
	if loc == nil {
		loc = time.UTC
	}
	local := at.In(loc)
	now := local.Hour()*60 + local.Minute()
	if start < end {
		return now >= start && now < end
	}
	return now >= start || now < end
}

// ValidBreakWindow reports whether a window is well formed: both halves present
// or neither, each "HH:MM", and a start different from the end (a zero-length
// daypart says nothing).
func ValidBreakWindow(start, end *string) (string, bool) {
	if start == nil && end == nil {
		return "", true
	}
	if start == nil || end == nil {
		return "window_start_local and window_end_local must be set together", false
	}
	s, ok := clockMinutes(*start)
	if !ok {
		return "window_start_local must be HH:MM", false
	}
	e, ok := clockMinutes(*end)
	if !ok {
		return "window_end_local must be HH:MM", false
	}
	if s == e {
		return "window_start_local and window_end_local must differ", false
	}
	return "", true
}

// clockMinutes parses "HH:MM" into minutes since midnight. It demands exactly
// five characters, so "9:00" is refused: a window is read back and printed, and
// two spellings of one instant would be two different strings in the row.
func clockMinutes(s string) (int, bool) {
	if len(s) != 5 || s[2] != ':' {
		return 0, false
	}
	t, err := time.Parse("15:04", s)
	if err != nil {
		return 0, false
	}
	return t.Hour()*60 + t.Minute(), true
}
