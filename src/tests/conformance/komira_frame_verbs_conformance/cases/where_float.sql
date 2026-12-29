-- order: query
-- s.where(cond, -1.0) over a float column with NULLs.
SELECT id, CASE WHEN x >= 1.5 THEN x ELSE -1.0 END AS x FROM num ORDER BY id
