-- order: query
-- s.case_when([(a < 0, -1), (a == 0, 100)]): the first condition that holds picks the value; none keeps s.
SELECT id, CASE WHEN a < 0 THEN -1 WHEN a = 0 THEN 100 ELSE a END AS a FROM num ORDER BY id
