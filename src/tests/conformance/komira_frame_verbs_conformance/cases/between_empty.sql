-- order: query
-- s.between over no rows.
SELECT id, a BETWEEN -7 AND 5 AS a FROM num WHERE id < 0 ORDER BY id
