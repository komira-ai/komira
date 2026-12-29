-- A Hive-partitioned dataset, made by COPY over a query of literal rows:
-- PARTITION_BY writes one directory per yr and region (sales/yr=2028/
-- region=east/ and so on), each holding one Parquet file.
COPY (
  SELECT 1 AS order_id, 120 AS amount, 2028 AS yr, 'east' AS region
  UNION ALL SELECT 2, 80, 2028, 'east'
  UNION ALL SELECT 3, 45, 2028, 'west'
  UNION ALL SELECT 4, 200, 2029, 'east'
  UNION ALL SELECT 5, 150, 2029, 'east'
  UNION ALL SELECT 6, 60, 2029, 'west'
) TO 'sales' (FORMAT parquet, PARTITION_BY (yr, region));

-- The glob finds every file; yr and region become columns. A WHERE on a
-- partition column keeps only the matching directories.
SELECT order_id, yr, region
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
WHERE yr = 2029
ORDER BY order_id;

SELECT region, count(*) AS n
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
WHERE yr = 2029
GROUP BY region
ORDER BY region;

-- Every file, with no WHERE.
SELECT order_id, region
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
ORDER BY order_id;
