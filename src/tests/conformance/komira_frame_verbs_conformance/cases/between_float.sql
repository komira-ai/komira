-- order: query
-- s.between(0.0, 5.0) over a float column: both ends kept.
SELECT id, x BETWEEN 0.0 AND 5.0 AS x FROM num ORDER BY id
