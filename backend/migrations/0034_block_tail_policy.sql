-- What a block does with a slot leftover that no whole programme fits
-- (issue #108, migration 0034).
--
-- block.tail_policy is the choice, per block, because the block is what leaves
-- the leftover: its items decide whether the last round lands on the slot
-- boundary, and its tail pool decides what covers the gap.
--
--   'filler' — the behaviour every block had before this column existed: the
--              tail filler covers the leftover with whole pool items, however
--              many short ones it takes.
--   'cut'    — the next programme of the block is aired, cut at the boundary
--              (an entry that ends where the slot does), as long as the cut
--              takes no more than block.tail_cut_limit_ms off its end. When it
--              would, the block falls back to 'filler': a programme cut down to
--              its last two minutes is filler with a title card.
--   'skip'   — nothing covers the leftover. A viewing gap, which the grid keeps
--              (players hold the last frame or idle) and which
--              GET /channels/{id}/epg-warnings reports as unfilled-slot.
--
-- tail_cut_limit_ms is the longest cut 'cut' accepts, in milliseconds, and is
-- ignored by the other policies. NULL means the default the expansion applies
-- (defaultTailCutMs, 15 minutes today) rather than "no cut": an unset limit has
-- to mean something usable, or turning 'cut' on would silently do nothing.
ALTER TABLE block ADD COLUMN tail_policy TEXT NOT NULL DEFAULT 'filler' CHECK (tail_policy IN ('filler', 'cut', 'skip'));

ALTER TABLE block ADD COLUMN tail_cut_limit_ms INTEGER CHECK (tail_cut_limit_ms IS NULL OR tail_cut_limit_ms > 0);
