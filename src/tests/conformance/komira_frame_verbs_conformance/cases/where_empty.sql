-- order: query
-- s.where(cond) over no rows.
SELECT id, CASE WHEN a > 0 THEN a ELSE NULL END AS a FROM num WHERE id < 0 ORDER BY id
