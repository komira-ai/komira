-- order: query
-- s.between(-7, 5): both ends kept; NULL where the value is NULL.
SELECT id, a BETWEEN -7 AND 5 AS a FROM num ORDER BY id
