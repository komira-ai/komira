-- The input file, made by COPY over a query of literal rows. Order 6 has no
-- amount: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Di', 'east', NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- count(*) counts the rows of each GROUP BY key. Sort by the count, and
-- break its ties by the key.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY orders DESC, region;

-- The two biggest groups: LIMIT after the sort.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY orders DESC, region
LIMIT 2;

-- Two keys: one row per pair that occurs.
SELECT region, customer, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region, customer
ORDER BY region, customer;

-- count(amount) counts the values that are not NULL; count(*) counts rows.
SELECT region, count(*) AS orders, count(amount) AS with_amount
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;

-- HAVING keeps the groups whose count passes a test.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
HAVING count(*) > 1
ORDER BY region;
