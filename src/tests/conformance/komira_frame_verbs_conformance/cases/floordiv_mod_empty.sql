-- order: query
-- a // b and a % b over no rows.
SELECT id, CASE WHEN b = 0 THEN NULL ELSE a // b - CASE WHEN a % b <> 0 AND (a % b < 0) <> (b < 0) THEN 1 ELSE 0 END END AS q, CASE WHEN b = 0 THEN NULL ELSE a % b + b * CASE WHEN a % b <> 0 AND (a % b < 0) <> (b < 0) THEN 1 ELSE 0 END END AS r FROM num WHERE id < 0 ORDER BY id
