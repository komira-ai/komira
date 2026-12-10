-- order: query
-- pivot_table(aggfunc='count'): the values that are not NULL of each cell; a cell with no rows is NULL.
SELECT region, CASE WHEN count(*) FILTER (WHERE product = 'cap') > 0 THEN count(amount) FILTER (WHERE product = 'cap') END AS cap, CASE WHEN count(*) FILTER (WHERE product = 'ink') > 0 THEN count(amount) FILTER (WHERE product = 'ink') END AS ink, CASE WHEN count(*) FILTER (WHERE product = 'pen') > 0 THEN count(amount) FILTER (WHERE product = 'pen') END AS pen FROM sales WHERE region IS NOT NULL AND product IS NOT NULL GROUP BY region ORDER BY region
