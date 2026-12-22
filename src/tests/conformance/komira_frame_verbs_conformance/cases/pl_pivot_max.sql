-- order: query
-- LazyFrame.pivot(aggregate_function='max'): NULL for a cell with no values.
SELECT region, max(amount) FILTER (WHERE product = 'ink') AS ink, max(amount) FILTER (WHERE product = 'pen') AS pen, max(amount) FILTER (WHERE product = 'cap') AS cap, max(amount) FILTER (WHERE product = 'zzz') AS zzz FROM sales GROUP BY region ORDER BY region NULLS LAST
