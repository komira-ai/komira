-- The two input files, made by COPY over a query of literal rows.
-- Bo has no order, and order 13 has customer 9, who is not listed.
COPY (
  SELECT 1 AS customer_id, 'Ana' AS name
  UNION ALL SELECT 2, 'Bo'
  UNION ALL SELECT 3, 'Cy'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id, 120 AS amount
  UNION ALL SELECT 11, 1, 45
  UNION ALL SELECT 12, 3, 200
  UNION ALL SELECT 13, 9, 70
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LEFT JOIN keeps every customer. Bo has no order, so Bo's order columns
-- are NULL. Order 13 matches no customer, so it is left out.
SELECT c.name AS name, o.order_id AS order_id, o.amount AS amount
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
ORDER BY c.name, o.order_id;

-- Only the unmatched rows: the customers with no order.
SELECT c.name AS name
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
WHERE o.order_id IS NULL
ORDER BY c.name;

-- count(o.order_id) skips NULLs, so a customer with no order counts 0.
-- count(*) counts Bo's one row of NULLs as 1.
SELECT c.name AS name, count(o.order_id) AS n_orders, count(*) AS n_rows
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
GROUP BY c.name
ORDER BY c.name;
