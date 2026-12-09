-- order: query
-- forward_fill(), backward_fill() and interpolate() over no rows.
SELECT id, v AS f, v AS b, v AS i FROM seq WHERE id < 0 ORDER BY id
