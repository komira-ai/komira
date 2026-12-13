-- order: query
-- s.case_when over no rows.
SELECT id, CASE WHEN a < 0 THEN -1 WHEN a = 0 THEN 100 ELSE a END AS a FROM num WHERE id < 0 ORDER BY id
