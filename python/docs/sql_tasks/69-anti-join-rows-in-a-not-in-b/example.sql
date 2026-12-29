-- The two input files, made by COPY over a query of literal rows.
-- Ana has two orders and Cy one; Bo and Di have none. Order 13 names
-- customer 9, who is not listed, and order 14 has no customer: NULLIF(0, 0)
-- is an integer NULL, which COPY writes as an empty field and read_csv reads
-- back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name
  UNION ALL SELECT 2, 'Bo'
  UNION ALL SELECT 3, 'Cy'
  UNION ALL SELECT 4, 'Di'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id
  UNION ALL SELECT 11, 1
  UNION ALL SELECT 12, 3
  UNION ALL SELECT 13, 9
  UNION ALL SELECT 14, NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- NOT EXISTS keeps the customers that have no order.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE NOT EXISTS (
  SELECT 1 FROM read_csv('orders.csv') AS o WHERE o.customer_id = c.id
)
ORDER BY id;

-- ANTI JOIN says the same in FROM: each customer with no matching order,
-- once, with none of the orders' columns.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c ANTI JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.id
ORDER BY id;

-- A LEFT JOIN, kept where no order matched.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.id
WHERE o.order_id IS NULL
ORDER BY id;

-- NOT IN gives no row here: order 14's customer_id is NULL, and
-- x NOT IN (a list that holds a NULL) is never true.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv'))
ORDER BY id;

-- Leave the NULLs out of the list, and NOT IN finds Bo and Di.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE c.id NOT IN (
  SELECT customer_id FROM read_csv('orders.csv') WHERE customer_id IS NOT NULL
)
ORDER BY id;

-- The other way round: the orders whose customer is not listed. Order 14's
-- NULL matches no customer, so it is kept too.
SELECT o.order_id AS order_id, o.customer_id AS customer_id
FROM read_csv('orders.csv') AS o
WHERE NOT EXISTS (
  SELECT 1 FROM read_csv('customers.csv') AS c WHERE c.id = o.customer_id
)
ORDER BY order_id;
