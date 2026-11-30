-- Issue #121: a break template can be limited to a daypart, so one
-- presentation covers a set of blocks instead of one cloned template per block.
--
-- Before: a template was scoped to one channel or one block and had no notion
-- of time, so a night strand authored as one block per show (the only way to
-- write a fixed 30-minute grid) fell back to the channel's template and lost its
-- identity; the workaround was cloning the same three templates onto every new
-- block, 18 rows to keep in sync by hand for six blocks.
--
-- After: window_start_local/window_end_local ("HH:MM" in the channel's
-- timezone, both or neither) limit the template to a daypart. A template with
-- no window always applies, so every existing row keeps its exact behaviour.
ALTER TABLE break_template ADD COLUMN window_start_local TEXT;
ALTER TABLE break_template ADD COLUMN window_end_local TEXT;
