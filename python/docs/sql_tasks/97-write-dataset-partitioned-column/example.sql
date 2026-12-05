-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 120 AS amount, 2027 AS year, 1 AS month
  UNION ALL SELECT 2, 40, 2027, 2
  UNION ALL SELECT 3, 75, 2028, 1
  UNION ALL SELECT 4, 200, 2027, 1
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- PARTITION_BY writes one directory per (year, month) pair, with one file in
-- each, and answers how many rows it wrote.
COPY (
  SELECT order_id, amount, year, month
  FROM read_csv('sales.csv')
  ORDER BY order_id
) TO 'sales_by_month' (FORMAT parquet, PARTITION_BY (year, month));

-- The files, named relative to the directory: each one is read by its path,
-- and holds the rows of its (year, month) pair.
SELECT file, n
FROM (
  SELECT 'year=2027/month=1/data_0.parquet' AS file, count(*) AS n
  FROM read_parquet('sales_by_month/year=2027/month=1/data_0.parquet')
  UNION ALL SELECT 'year=2027/month=2/data_0.parquet', count(*)
  FROM read_parquet('sales_by_month/year=2027/month=2/data_0.parquet')
  UNION ALL SELECT 'year=2028/month=1/data_0.parquet', count(*)
  FROM read_parquet('sales_by_month/year=2028/month=1/data_0.parquet')
) AS files
ORDER BY file;

-- Read the tree back: the year and month directories become columns again.
SELECT order_id, amount, year, month
FROM read_parquet('sales_by_month/**/*.parquet', hive_partitioning = true)
ORDER BY order_id;

-- A WHERE on a partition column reads only the matching directory.
SELECT order_id
FROM read_parquet('sales_by_month/**/*.parquet', hive_partitioning = true)
WHERE year = 2027 AND month = 1
ORDER BY order_id;
