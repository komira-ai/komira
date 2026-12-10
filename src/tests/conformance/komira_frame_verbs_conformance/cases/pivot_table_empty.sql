-- order: query
-- pivot_table over no rows: the index column alone.
SELECT region FROM sales WHERE region = 'none' GROUP BY region ORDER BY region
