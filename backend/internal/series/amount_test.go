package series

import (
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

func intp(n int) *int { return &n }

func TestNewAmountDuration(t *testing.T) {
	got, err := NewAmount(&domain.SeriesAmountInput{Mode: domain.AmountDuration, Minutes: intp(30)})
	if err != nil {
		t.Fatalf("duration accepted: %v", err)
	}
	if got.Mode != domain.AmountDuration || got.Minutes != 30 || got.Count != 0 {
		t.Fatalf("amount = %+v, want a 30-minute duration", got)
	}
	if budget, ok := got.Budget(); !ok || budget.Minutes() != 30 {
		t.Fatalf("budget = %v %v, want 30 minutes", budget, ok)
	}

	// A nil amount still means one episode per visit, and the other modes keep
	// refusing a budget.
	if got, err := NewAmount(nil); err != nil || got.Mode != domain.AmountCount || got.Count != 1 {
		t.Fatalf("nil = %+v %v, want one episode", got, err)
	}
	for _, in := range []*domain.SeriesAmountInput{
		{Mode: domain.AmountDuration},
		{Mode: domain.AmountDuration, Minutes: intp(0)},
		{Mode: domain.AmountDuration, Minutes: intp(1441)},
		{Mode: domain.AmountDuration, Minutes: intp(30), Count: intp(1)},
		{Mode: domain.AmountCount, Count: intp(2), Minutes: intp(30)},
		{Mode: domain.AmountSlotEnd, Minutes: intp(30)},
		{Mode: "minutes"},
	} {
		if _, err := NewAmount(in); err == nil {
			t.Errorf("%+v accepted", in)
		}
	}
}

func TestEffectiveAmountDuration(t *testing.T) {
	spec := domain.SeriesSpec{Amount: &domain.SeriesAmount{Mode: domain.AmountDuration, Minutes: 45}}
	if got := spec.EffectiveAmount(); got.Minutes != 45 || got.Mode != domain.AmountDuration {
		t.Fatalf("effective amount = %+v, want the stored 45-minute duration", got)
	}
	// A stored duration with no minutes cannot come from a validated request,
	// but a spec written some other way must not become a zero-length budget.
	spec = domain.SeriesSpec{Amount: &domain.SeriesAmount{Mode: domain.AmountDuration}}
	if got := spec.EffectiveAmount(); got.Minutes != domain.AmountMinutesMin {
		t.Fatalf("effective amount = %+v, want the minimum minutes", got)
	}
}
