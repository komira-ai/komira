-- order: query
-- pivot_table(values='price', aggfunc='sum') of a float column: NULL prices add nothing.
SELECT region, CASE WHEN count(*) FILTER (WHERE product = 'cap') > 0 THEN coalesce(sum(price) FILTER (WHERE product = 'cap'), 0) END AS cap, CASE WHEN count(*) FILTER (WHERE product = 'ink') > 0 THEN coalesce(sum(price) FILTER (WHERE product = 'ink'), 0) END AS ink, CASE WHEN count(*) FILTER (WHERE product = 'pen') > 0 THEN coalesce(sum(price) FILTER (WHERE product = 'pen'), 0) END AS pen FROM sales WHERE region IS NOT NULL AND product IS NOT NULL GROUP BY region ORDER BY region
