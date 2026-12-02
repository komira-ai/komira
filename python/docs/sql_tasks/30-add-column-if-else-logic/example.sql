-- The input file, made by COPY over a query of literal rows. NULLIF(0, 0)
-- is an integer NULL, which COPY writes as an empty field: order 5 has no
-- amount.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 45
  UNION ALL SELECT 4, 'Ana', 200
  UNION ALL SELECT 5, 'Bo', NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- CASE WHEN tries the branches in order; ELSE covers the rest.
SELECT order_id, amount,
  CASE WHEN amount >= 100 THEN 'large'
       WHEN amount >= 50 THEN 'medium'
       WHEN amount IS NULL THEN 'unknown'
       ELSE 'small' END AS size
FROM read_csv('orders.csv')
ORDER BY order_id;

-- Without the IS NULL branch, a NULL amount matches no WHEN, so ELSE
-- takes it.
SELECT order_id, amount,
  CASE WHEN amount >= 100 THEN 'large'
       WHEN amount >= 50 THEN 'medium'
       ELSE 'small' END AS size
FROM read_csv('orders.csv')
ORDER BY order_id;
