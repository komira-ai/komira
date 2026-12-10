-- order: query
-- s.where(cond, other) with other a column of the same frame.
SELECT id, CASE WHEN b > 0 THEN a ELSE b END AS a FROM num ORDER BY id
