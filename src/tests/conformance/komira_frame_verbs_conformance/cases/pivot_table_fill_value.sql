-- order: query
-- pivot_table(aggfunc='mean', fill_value=0): a missing cell is 0.
SELECT region, coalesce(avg(amount) FILTER (WHERE product = 'cap'), 0) AS cap, coalesce(avg(amount) FILTER (WHERE product = 'ink'), 0) AS ink, coalesce(avg(amount) FILTER (WHERE product = 'pen'), 0) AS pen FROM sales WHERE region IS NOT NULL AND product IS NOT NULL AND amount IS NOT NULL GROUP BY region ORDER BY region
