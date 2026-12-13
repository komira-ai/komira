-- order: query
-- a % b over int64: the remainder with the sign of b, in integers: DuckDB's truncating a % b, plus b where it is not 0 and its sign is not b's; NULL where b is 0 or either is NULL.
SELECT id, CASE WHEN b = 0 THEN NULL ELSE a % b + b * CASE WHEN a % b <> 0 AND (a % b < 0) <> (b < 0) THEN 1 ELSE 0 END END AS r FROM num ORDER BY id
