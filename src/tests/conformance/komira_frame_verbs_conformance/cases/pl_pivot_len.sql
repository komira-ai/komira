-- order: query
-- LazyFrame.pivot(aggregate_function='len'): the rows of each cell, 0 for none.
SELECT region, count(*) FILTER (WHERE product = 'ink') AS ink, count(*) FILTER (WHERE product = 'pen') AS pen, count(*) FILTER (WHERE product = 'cap') AS cap, count(*) FILTER (WHERE product = 'zzz') AS zzz FROM sales GROUP BY region ORDER BY region NULLS LAST
