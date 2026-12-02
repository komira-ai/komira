-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Cy', 'south', 60
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- IN keeps the rows whose value is in the list.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE region IN ('east', 'north')
ORDER BY order_id;

-- NOT IN keeps the others.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE region NOT IN ('east', 'north')
ORDER BY order_id;

-- Numbers work the same way.
SELECT order_id, customer
FROM read_csv('orders.csv')
WHERE order_id IN (2, 4, 6)
ORDER BY order_id;

-- The list can be the answer of a query: the orders of every customer who
-- has an order in the east.
SELECT order_id, customer
FROM read_csv('orders.csv')
WHERE customer IN (SELECT customer FROM read_csv('orders.csv') WHERE region = 'east')
ORDER BY order_id;
