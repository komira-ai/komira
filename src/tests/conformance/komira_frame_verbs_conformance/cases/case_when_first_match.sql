-- order: query
-- s.case_when([(a > 0, 1), (a > 5, 2)]): an earlier condition wins over a later one that also holds.
SELECT id, CASE WHEN a > 0 THEN 1 WHEN a > 5 THEN 2 ELSE a END AS a FROM num ORDER BY id
