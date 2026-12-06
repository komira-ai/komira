-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount, 'gift' AS note
  UNION ALL SELECT 2, 'Bo', 'west', 80, 'rush'
  UNION ALL SELECT 3, 'Cy', 'north', 200, 'gift'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LIMIT 0 answers no row, so it prints the file's column names alone.
SELECT * FROM read_csv('orders.csv') LIMIT 0;

-- Name the columns you want, in the order you want them.
SELECT order_id, customer, amount FROM read_csv('orders.csv') ORDER BY order_id;

-- * EXCLUDE drops the columns it names and keeps the rest in the file's order.
SELECT * EXCLUDE (region, note) FROM read_csv('orders.csv') ORDER BY order_id;

-- One name may go without the parentheses.
SELECT * EXCLUDE note FROM read_csv('orders.csv') ORDER BY order_id;
