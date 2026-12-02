-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 40
  UNION ALL SELECT 3, 'Ana', 75
  UNION ALL SELECT 4, 'Cy', 200
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- COPY writes a query's rows to one Parquet file and answers how many it
-- wrote.
COPY (
  SELECT order_id, customer, amount
  FROM read_csv('orders.csv')
  WHERE amount >= 75
  ORDER BY order_id
) TO 'big_orders.parquet' (FORMAT parquet);

-- Read the file back to check it.
SELECT *
FROM read_parquet('big_orders.parquet')
ORDER BY order_id;

SELECT customer, sum(amount) AS total
FROM read_parquet('big_orders.parquet')
GROUP BY customer
ORDER BY customer;

-- COMPRESSION picks the codec of the file.
COPY (
  SELECT *
  FROM read_parquet('big_orders.parquet')
  WHERE customer = 'Ana'
  ORDER BY order_id
) TO 'ana.parquet' (FORMAT parquet, COMPRESSION zstd);

SELECT *
FROM read_parquet('ana.parquet')
ORDER BY order_id;
