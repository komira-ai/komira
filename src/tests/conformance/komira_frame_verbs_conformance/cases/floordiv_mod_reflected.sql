-- order: query
-- 100 // a and 100 % a: the literal on the left, in integers as floordiv_int and mod_int; NULL where a is 0 or NULL.
SELECT id, CASE WHEN a = 0 THEN NULL ELSE 100 // a - CASE WHEN 100 % a <> 0 AND (100 % a < 0) <> (a < 0) THEN 1 ELSE 0 END END AS q, CASE WHEN a = 0 THEN NULL ELSE 100 % a + a * CASE WHEN 100 % a <> 0 AND (100 % a < 0) <> (a < 0) THEN 1 ELSE 0 END END AS r FROM num ORDER BY id
