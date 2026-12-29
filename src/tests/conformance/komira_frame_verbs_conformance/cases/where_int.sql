-- order: query
-- s.where(cond): the value where cond holds, NULL elsewhere; a NULL cond is not true.
SELECT id, CASE WHEN a > 0 THEN a ELSE NULL END AS a FROM num ORDER BY id
