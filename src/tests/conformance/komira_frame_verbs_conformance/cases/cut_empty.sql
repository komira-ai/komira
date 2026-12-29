-- order: query
-- komira.cut over no rows.
SELECT id, CASE WHEN x > 0 AND x <= 5 THEN 0 WHEN x > 5 AND x <= 10 THEN 1 END AS x FROM num WHERE id < 0 ORDER BY id
