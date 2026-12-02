-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'west', 80
  UNION ALL SELECT 3, 'east', 45
  UNION ALL SELECT 4, 'north', 200
  UNION ALL SELECT 5, 'west', 150
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- GROUP BY the column, sum() the other, ORDER BY to fix the row order.
SELECT region, sum(amount) AS total
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;

-- Several aggregates in one pass, each named.
SELECT region, count(*) AS orders, sum(amount) AS total, max(amount) AS largest
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;
