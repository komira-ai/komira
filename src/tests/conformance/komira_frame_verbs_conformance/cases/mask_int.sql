-- order: query
-- s.mask(cond): NULL where cond holds, the value elsewhere; a NULL cond keeps the value.
SELECT id, CASE WHEN a < 0 THEN NULL ELSE a END AS a FROM num ORDER BY id
