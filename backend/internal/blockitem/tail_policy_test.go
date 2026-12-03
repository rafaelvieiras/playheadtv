package blockitem

import (
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

func TestNewTailPolicy_ResolvesWhatTheBlockKeeps(t *testing.T) {
	prev := &domain.Block{TailPolicy: domain.TailPolicySkip}

	for _, tc := range []struct {
		name       string
		policy     string
		prev       *domain.Block
		wantPolicy string
		wantErr    string
	}{
		{name: "a new block defaults to filler", wantPolicy: domain.TailPolicyFiller},
		{name: "filler is stored as sent", policy: domain.TailPolicyFiller, wantPolicy: domain.TailPolicyFiller},
		{name: "skip is stored as sent", policy: domain.TailPolicySkip, wantPolicy: domain.TailPolicySkip},
		{name: "omitting it keeps the stored one", prev: prev, wantPolicy: domain.TailPolicySkip},
		{name: "an unknown policy is refused", policy: "trim", wantErr: "must be filler or skip"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			policy, err := NewTailPolicy(tc.policy, tc.prev)
			if tc.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
					t.Fatalf("got %q/%v, want an error containing %q", policy, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if policy != tc.wantPolicy {
				t.Fatalf("got %q, want %q", policy, tc.wantPolicy)
			}
		})
	}
}

// A block stored with the retired policy is refused on write rather than
// silently accepted: whoever sends it has to learn that the fragment it
// authored no longer airs (issue #162).
func TestNewTailPolicy_RefusesTheRetiredCut(t *testing.T) {
	if _, err := NewTailPolicy(domain.TailPolicyCut, nil); err == nil || !strings.Contains(err.Error(), "retired") {
		t.Fatalf("got %v, want an error naming the retirement", err)
	}
}

// An edit that does not mention the policy resolves the stored one, and a stored
// 'cut' resolves to filler: saving the block is what clears the retirement
// instead of persisting it again.
func TestNewTailPolicy_ClearsAStoredCutOnTheNextWrite(t *testing.T) {
	prev := &domain.Block{TailPolicy: domain.TailPolicyCut}
	policy, err := NewTailPolicy("", prev)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if policy != domain.TailPolicyFiller {
		t.Fatalf("got %q, want %q", policy, domain.TailPolicyFiller)
	}
}

func TestNewAutoFit_KeepsTheStoredSetting(t *testing.T) {
	on, off := true, false
	if got := NewAutoFit(nil, nil); got {
		t.Fatalf("a new block got auto_fit=%v, want off", got)
	}
	if got := NewAutoFit(&on, &domain.Block{}); !got {
		t.Fatalf("an explicit true was dropped")
	}
	if got := NewAutoFit(&off, &domain.Block{AutoFit: true}); got {
		t.Fatalf("an explicit false did not turn it off")
	}
	if got := NewAutoFit(nil, &domain.Block{AutoFit: true}); !got {
		t.Fatalf("omitting it dropped the stored value")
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
	// The retired value is kept on the row so the warning can name it, while the
	// expansion reads it as filler.
	b = domain.Block{TailPolicy: domain.TailPolicyCut}
	b.FillTailPolicy()
	if b.TailPolicy != domain.TailPolicyCut || !b.TailPolicyRetired() {
		t.Fatalf("got %q, want the retired policy kept for the report", b.TailPolicy)
	}
	if got := b.EffectiveTailPolicy(); got != domain.TailPolicyFiller {
		t.Fatalf("the expansion reads %q, want %q", got, domain.TailPolicyFiller)
	}
	if b.TailCutLimitMs != domain.DefaultTailCutMs {
		t.Fatalf("got %d, want the default limit", b.TailCutLimitMs)
	}
}
