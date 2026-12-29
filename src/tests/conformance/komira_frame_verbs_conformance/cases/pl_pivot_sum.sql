-- order: query
-- LazyFrame.pivot('product', on_columns=['ink', 'pen', 'cap', 'zzz'], index='region', values='amount', aggregate_function='sum'): one column per listed value in that order; a cell sums its values, 0 when it has none; a NULL region is a group of its own.
SELECT region, coalesce(sum(amount) FILTER (WHERE product = 'ink'), 0) AS ink, coalesce(sum(amount) FILTER (WHERE product = 'pen'), 0) AS pen, coalesce(sum(amount) FILTER (WHERE product = 'cap'), 0) AS cap, coalesce(sum(amount) FILTER (WHERE product = 'zzz'), 0) AS zzz FROM sales GROUP BY region ORDER BY region NULLS LAST
