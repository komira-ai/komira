-- order: query
-- s.ffill(), s.bfill() and s.interpolate() of rows whose every value is NULL.
SELECT id, v AS f, v AS b, v AS i FROM seq WHERE id IN (3, 4, 6) ORDER BY id
