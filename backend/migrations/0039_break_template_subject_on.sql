-- A break template's series filter (#163) reads one programme at the boundary.
-- That is the programme that ended for a "welcome back" bumper and the one
-- about to air for an "up next" bumper, and until this column the filter could
-- only ask about the first (issue #165). 'ended' is what every row written
-- before the column meant, so it is the backfill value.
ALTER TABLE break_template ADD COLUMN subject_on TEXT NOT NULL DEFAULT 'ended';
