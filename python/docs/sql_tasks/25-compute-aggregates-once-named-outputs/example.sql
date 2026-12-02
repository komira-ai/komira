-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Cy', 'north', 60
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- Every aggregate is a select item, and AS names its output column.
SELECT count(*) AS orders, sum(amount) AS revenue,
  min(amount) AS smallest, max(amount) AS largest,
  count(DISTINCT customer) AS customers
FROM read_csv('orders.csv');

-- The same per group: the key columns, then the named aggregates.
SELECT region, count(*) AS orders, sum(amount) AS revenue, max(amount) AS largest
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;
