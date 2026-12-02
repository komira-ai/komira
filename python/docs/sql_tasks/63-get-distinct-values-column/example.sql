-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region
  UNION ALL SELECT 2, 'Bo', 'west'
  UNION ALL SELECT 3, 'Ana', 'east'
  UNION ALL SELECT 4, 'Cy', 'north'
  UNION ALL SELECT 5, 'Bo', 'west'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- DISTINCT keeps one row per value, sorted for a stable order.
SELECT DISTINCT region
FROM read_csv('orders.csv')
ORDER BY region;

-- count(DISTINCT ...) is how many values there are.
SELECT count(DISTINCT region) AS regions
FROM read_csv('orders.csv');

-- Over two columns, DISTINCT keeps one row per pair that occurs.
SELECT DISTINCT customer, region
FROM read_csv('orders.csv')
ORDER BY customer;
