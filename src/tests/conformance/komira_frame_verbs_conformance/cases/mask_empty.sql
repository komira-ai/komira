-- order: query
-- s.mask(cond) over no rows.
SELECT id, CASE WHEN a < 0 THEN NULL ELSE a END AS a FROM num WHERE id < 0 ORDER BY id
