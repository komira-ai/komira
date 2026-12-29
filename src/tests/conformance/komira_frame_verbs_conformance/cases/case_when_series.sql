-- order: query
-- s.case_when with a replacement that is a column expression, over a float column.
SELECT id, CASE WHEN x IS NULL THEN 0.0 WHEN x < 0 THEN x * -1.0 ELSE x END AS x FROM num ORDER BY id
