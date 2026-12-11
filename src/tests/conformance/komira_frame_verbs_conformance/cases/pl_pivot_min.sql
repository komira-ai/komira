-- order: query
-- LazyFrame.pivot(aggregate_function='min'): NULL for a cell with no values.
SELECT region, min(amount) FILTER (WHERE product = 'ink') AS ink, min(amount) FILTER (WHERE product = 'pen') AS pen, min(amount) FILTER (WHERE product = 'cap') AS cap, min(amount) FILTER (WHERE product = 'zzz') AS zzz FROM sales GROUP BY region ORDER BY region NULLS LAST
