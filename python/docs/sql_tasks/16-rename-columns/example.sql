-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 45
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- AS gives a column a new name in the result.
SELECT order_id AS id, customer AS name, amount AS total
FROM read_csv('orders.csv')
ORDER BY id;

-- An alias also names a computed column, and the other columns keep their names.
SELECT order_id, customer, amount * 2 AS double_amount
FROM read_csv('orders.csv')
ORDER BY order_id;

-- A column list after a subquery's alias renames its columns by position.
SELECT x, y
FROM (SELECT order_id, amount FROM read_csv('orders.csv')) d (x, y)
ORDER BY x;
