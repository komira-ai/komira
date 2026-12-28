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

-- The median and the quartiles, and the sample standard deviation and
-- variance, are DOUBLEs too, turned into whole hundredths the same way.
SELECT CAST(m * 100 AS BIGINT) AS median_x100,
  CAST(q1 * 100 AS BIGINT) AS q1_x100, CAST(q3 * 100 AS BIGINT) AS q3_x100,
  CAST(sd * 100 AS BIGINT) AS sd_x100, CAST(v * 100 AS BIGINT) AS var_x100
FROM (
  SELECT median(price) AS m, quantile_cont(price, 0.25) AS q1,
    quantile_cont(price, 0.75) AS q3, stddev_samp(price) AS sd,
    var_samp(price) AS v
  FROM read_csv('prices.csv')
);
