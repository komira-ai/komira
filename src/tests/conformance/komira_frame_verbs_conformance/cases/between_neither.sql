-- order: query
-- s.between(-7, 5, inclusive='neither').
SELECT id, a > -7 AND a < 5 AS a FROM num ORDER BY id
