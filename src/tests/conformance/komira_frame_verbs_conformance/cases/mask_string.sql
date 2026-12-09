-- order: query
-- s.mask(cond, 'other') over a string column with NULLs.
SELECT id, CASE WHEN s = 'q' THEN 'other' ELSE s END AS s FROM num ORDER BY id
