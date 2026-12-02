-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty cell:
-- the statistics skip it.
COPY (
  SELECT 'a' AS item, 10 AS price
  UNION ALL SELECT 'b', 20
  UNION ALL SELECT 'c', 20
  UNION ALL SELECT 'd', 30
  UNION ALL SELECT 'e', 51
  UNION ALL SELECT 'f', NULLIF(0, 0)
) TO 'prices.csv' (FORMAT csv, HEADER true);

-- One row of aggregates over the column.
SELECT count(*) AS rows, count(price) AS n, count(DISTINCT price) AS distinct_n,
  min(price) AS lo, max(price) AS hi, sum(price) AS total
FROM read_csv('prices.csv');

-- avg is a DOUBLE: an outer query turns it into whole hundredths.
SELECT n, CAST(mean * 100 AS BIGINT) AS mean_x100
FROM (
  SELECT count(price) AS n, avg(price) AS mean
  FROM read_csv('prices.csv')
);
