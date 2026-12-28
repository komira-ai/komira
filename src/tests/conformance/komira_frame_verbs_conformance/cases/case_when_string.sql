-- order: query
-- s.case_when over a string column with conditions on other columns.
SELECT id, CASE WHEN a > 5 THEN 'big' WHEN s IS NULL THEN 'none' ELSE s END AS s FROM num ORDER BY id
