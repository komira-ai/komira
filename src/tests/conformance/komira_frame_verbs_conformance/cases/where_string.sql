-- order: query
-- s.where(cond, 'z') over a string column with NULLs.
SELECT id, CASE WHEN s <> 'p' THEN s ELSE 'z' END AS s FROM num ORDER BY id
