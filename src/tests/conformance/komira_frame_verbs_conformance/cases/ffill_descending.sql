-- order: query
-- s.ffill() and s.bfill() of the frame sorted by id descending: they fill in that order.
SELECT id, last_value(v IGNORE NULLS) OVER (ORDER BY id DESC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS f, first_value(v IGNORE NULLS) OVER (ORDER BY id DESC ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS b FROM seq ORDER BY id
