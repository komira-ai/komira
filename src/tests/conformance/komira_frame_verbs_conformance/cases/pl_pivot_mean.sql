-- order: query
-- LazyFrame.pivot(aggregate_function='mean'): NULL for a cell with no values.
SELECT region, avg(amount) FILTER (WHERE product = 'ink') AS ink, avg(amount) FILTER (WHERE product = 'pen') AS pen, avg(amount) FILTER (WHERE product = 'cap') AS cap, avg(amount) FILTER (WHERE product = 'zzz') AS zzz FROM sales GROUP BY region ORDER BY region NULLS LAST
