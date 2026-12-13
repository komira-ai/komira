-- order: query
-- s.ffill(), s.bfill() and s.interpolate() over no rows.
SELECT id, v AS f, v AS b, v AS i FROM seq WHERE id < 0 ORDER BY id
