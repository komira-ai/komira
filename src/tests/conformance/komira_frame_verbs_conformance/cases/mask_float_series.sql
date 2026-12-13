-- order: query
-- s.mask(cond, other) with other an expression of the frame's columns.
SELECT id, CASE WHEN x > 5.0 THEN x - 5.0 ELSE x END AS x FROM num ORDER BY id
