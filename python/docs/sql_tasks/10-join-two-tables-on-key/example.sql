-- The two input files, made by COPY over a query of literal rows.
-- Both files have a city column. Order 13 has customer 4, who is not listed.
COPY (
  SELECT 1 AS customer_id, 'Ana' AS name, 'Oslo' AS city
  UNION ALL SELECT 2, 'Bo', 'Lima'
  UNION ALL SELECT 3, 'Cy', 'Rome'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id, 120 AS amount, 'Oslo' AS city
  UNION ALL SELECT 11, 2, 80, 'Bergen'
  UNION ALL SELECT 12, 1, 45, 'Oslo'
  UNION ALL SELECT 13, 4, 200, 'Rome'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- JOIN ... ON keeps the rows that match. read_csv reads each file in the
-- query itself.
SELECT o.order_id AS order_id, c.name AS name, o.amount AS amount
FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;

-- LEFT JOIN keeps every order and gives NULL where no customer matches.
SELECT o.order_id AS order_id, c.name AS name
FROM read_csv('orders.csv') AS o LEFT JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;

-- A name both tables have is told apart by its table alias. Give each an
-- output name of its own.
SELECT o.order_id AS order_id, o.city AS order_city, c.city AS customer_city
FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;
