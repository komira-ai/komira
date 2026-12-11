-- order: query
-- a // b over int64: the floor of the quotient (toward minus infinity), in integers: DuckDB's truncating a // b, less 1 where the remainder is not 0 and its sign is not b's; NULL where b is 0 or either is NULL.
SELECT id, CASE WHEN b = 0 THEN NULL ELSE a // b - CASE WHEN a % b <> 0 AND (a % b < 0) <> (b < 0) THEN 1 ELSE 0 END END AS q FROM num ORDER BY id
