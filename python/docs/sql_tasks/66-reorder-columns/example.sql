-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 200
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LIMIT 0 answers no row: the file's column names, in the file's order.
SELECT * FROM read_csv('orders.csv') LIMIT 0;

-- The columns come out in the order SELECT names them.
SELECT amount, order_id, customer FROM read_csv('orders.csv') ORDER BY order_id;

-- To move one column to the front, name it first, then the others.
SELECT customer, order_id, amount FROM read_csv('orders.csv') ORDER BY order_id;
