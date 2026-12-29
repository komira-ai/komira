-- order: query
-- LazyFrame.pivot over no rows: no rows, every listed column.
SELECT region, coalesce(sum(amount) FILTER (WHERE product = 'ink'), 0) AS ink, coalesce(sum(amount) FILTER (WHERE product = 'pen'), 0) AS pen, coalesce(sum(amount) FILTER (WHERE product = 'cap'), 0) AS cap, coalesce(sum(amount) FILTER (WHERE product = 'zzz'), 0) AS zzz FROM sales WHERE region = 'none' GROUP BY region ORDER BY region
