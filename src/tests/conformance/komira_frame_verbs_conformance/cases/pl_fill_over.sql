-- order: query
-- forward_fill() and backward_fill() inside over('k', order_by='id'): each partition fills on its own.
SELECT id, last_value(n IGNORE NULLS) OVER (PARTITION BY k ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS f, first_value(n IGNORE NULLS) OVER (PARTITION BY k ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS b FROM seq ORDER BY id
