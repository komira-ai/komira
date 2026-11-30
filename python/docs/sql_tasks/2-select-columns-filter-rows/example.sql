-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- The columns you want in SELECT, the condition in WHERE.
SELECT order_id, customer, amount
FROM read_csv('orders.csv')
WHERE amount > 100
ORDER BY order_id;

-- Several conditions, and a list of allowed values.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE amount >= 45 AND region IN ('east', 'north')
ORDER BY order_id;

-- Conditions on two columns, one column selected.
SELECT order_id
FROM read_csv('orders.csv')
WHERE region = 'west' AND amount > 100
ORDER BY order_id;
