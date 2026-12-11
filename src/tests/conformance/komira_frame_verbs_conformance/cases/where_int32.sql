-- order: query
-- s.where(cond, 0) over an int32 column: the answer stays int32.
SELECT id, CASE WHEN c <> 7 THEN c ELSE 0 END AS c FROM num ORDER BY id
