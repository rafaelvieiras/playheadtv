package blockitem

import (
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

func TestNewTailPolicy_ResolvesWhatTheBlockKeeps(t *testing.T) {
	limit := func(ms int64) *int64 { return &ms }
	prev := &domain.Block{TailPolicy: domain.TailPolicySkip, TailCutLimitMs: 10 * 60 * 1000}

	for _, tc := range []struct {
		name       string
		policy     string
		limit      *int64
		prev       *domain.Block
		wantPolicy string
		wantLimit  int64
		wantErr    bool
	}{
		{name: "a new block defaults to filler", wantPolicy: domain.TailPolicyFiller, wantLimit: domain.DefaultTailCutMs},
		{name: "the policy is stored as sent", policy: domain.TailPolicyCut, wantPolicy: domain.TailPolicyCut, wantLimit: domain.DefaultTailCutMs},
		{name: "a limit replaces the default", policy: domain.TailPolicyCut, limit: limit(30 * 60 * 1000), wantPolicy: domain.TailPolicyCut, wantLimit: 30 * 60 * 1000},
		{name: "omitting both keeps the stored ones", prev: prev, wantPolicy: domain.TailPolicySkip, wantLimit: 10 * 60 * 1000},
		{name: "a new policy keeps the stored limit", policy: domain.TailPolicyCut, prev: prev, wantPolicy: domain.TailPolicyCut, wantLimit: 10 * 60 * 1000},
		{name: "an unknown policy is refused", policy: "trim", wantErr: true},
		{name: "a negative limit is refused", limit: limit(-1), wantErr: true},
		{name: "a limit past the cap is refused", limit: limit(domain.MaxTailCutMs + 1), wantErr: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			policy, ms, err := NewTailPolicy(tc.policy, tc.limit, tc.prev)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("got %q/%d, want an error", policy, ms)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if policy != tc.wantPolicy || ms != tc.wantLimit {
				t.Fatalf("got %q/%d, want %q/%d", policy, ms, tc.wantPolicy, tc.wantLimit)
			}
		})
	}
}

func TestBlock_FillTailPolicy_NormalizesAStoredRow(t *testing.T) {
	// A row written before the column existed, or by SQL, must read as what the
	// expansion will do, not as an empty string and a zero.
	b := domain.Block{}
	b.FillTailPolicy()
	if b.TailPolicy != domain.TailPolicyFiller || b.TailCutLimitMs != domain.DefaultTailCutMs {
		t.Fatalf("got %q/%d", b.TailPolicy, b.TailCutLimitMs)
	}
	b = domain.Block{TailPolicy: domain.TailPolicyCut}
	b.FillTailPolicy()
	if b.TailPolicy != domain.TailPolicyCut || b.TailCutLimitMs != domain.DefaultTailCutMs {
		t.Fatalf("got %q/%d", b.TailPolicy, b.TailCutLimitMs)
	}
}
