-- The input file, made by COPY over a query of literal rows: one row per
-- sale, its date as ISO text and its amount in cents.
COPY (
  SELECT '2026-10-01' AS sold_on, 1050 AS cents
  UNION ALL SELECT '2026-10-01', 450
  UNION ALL SELECT '2026-10-02', 2000
  UNION ALL SELECT '2026-10-05', 750
  UNION ALL SELECT '2026-10-07', 850
  UNION ALL SELECT '2026-10-31', 400
  UNION ALL SELECT '2026-11-02', 650
  UNION ALL SELECT '2026-11-03', 950
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- date_trunc cuts each date down to the start of its day; GROUP BY the
-- bucket sums each one. The outer query prints the bucket's parts.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('day', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;

-- A week starts on Monday: 2026-10-01 and 2026-10-02 fall in the week of
-- 2026-09-28.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('week', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;

-- A month is named by its first day.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('month', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;
