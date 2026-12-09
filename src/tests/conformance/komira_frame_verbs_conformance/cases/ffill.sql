-- order: query
-- s.ffill() of a float, an int and a string column, the frame sorted by id: the last value at or before each row; NULL before the first.
SELECT id, last_value(v IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS v, last_value(n IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS n, last_value(s IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS s FROM seq ORDER BY id
