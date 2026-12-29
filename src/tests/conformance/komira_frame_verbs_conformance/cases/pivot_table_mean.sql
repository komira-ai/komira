-- order: query
-- pivot_table(aggfunc='mean'): rows whose value is NULL are left out first, so a region whose every value is NULL has no row; a cell with no values is NULL.
SELECT region, avg(amount) FILTER (WHERE product = 'cap') AS cap, avg(amount) FILTER (WHERE product = 'ink') AS ink, avg(amount) FILTER (WHERE product = 'pen') AS pen FROM sales WHERE region IS NOT NULL AND product IS NOT NULL AND amount IS NOT NULL GROUP BY region ORDER BY region
