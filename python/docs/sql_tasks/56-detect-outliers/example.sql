-- The input file, made by COPY over a query of literal rows: ten order
-- totals, two of them far from the rest.
COPY (
  SELECT 1 AS id, 10 AS total
  UNION ALL SELECT 2, 12
  UNION ALL SELECT 3, 11
  UNION ALL SELECT 4, 13
  UNION ALL SELECT 5, 12
  UNION ALL SELECT 6, 11
  UNION ALL SELECT 7, 10
  UNION ALL SELECT 8, 95
  UNION ALL SELECT 9, 12
  UNION ALL SELECT 10, -40
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- A z-score rule: flag a value more than 1.5 standard deviations from the
-- mean. stddev_pop is the population standard deviation. The z-score is a
-- DOUBLE: it is kept in hundredths, as an integer, and written as text with
-- two decimals.
WITH stats AS (
  SELECT avg(total) AS mean, stddev_pop(total) AS sd
  FROM read_csv('orders.csv')
),
flagged AS (
  SELECT id, total, CAST(round((total - mean) / sd * 100) AS BIGINT) AS h
  FROM read_csv('orders.csv'), stats
  WHERE abs(total - mean) > 1.5 * sd
)
SELECT id, total,
  concat(CASE WHEN h < 0 THEN '-' ELSE '' END,
    CAST(abs(h) // 100 AS VARCHAR), '.',
    CASE WHEN abs(h) % 100 < 10 THEN '0' ELSE '' END,
    CAST(abs(h) % 100 AS VARCHAR)) AS z
FROM flagged
ORDER BY id;

-- The same rule with a cut-off of 3: no value is that far, so the result
-- has its column names and no row.
WITH stats AS (
  SELECT avg(total) AS mean, stddev_pop(total) AS sd
  FROM read_csv('orders.csv')
)
SELECT id, total
FROM read_csv('orders.csv'), stats
WHERE abs(total - mean) > 3 * sd
ORDER BY id;

-- The quartiles, from quantile_cont, in whole hundredths: Q1 is 10.25 and
-- Q3 is 12.
SELECT CAST(q1 * 100 AS BIGINT) AS q1_x100, CAST(q3 * 100 AS BIGINT) AS q3_x100
FROM (
  SELECT quantile_cont(total, 0.25) AS q1, quantile_cont(total, 0.75) AS q3
  FROM read_csv('orders.csv')
);

-- The interquartile-range rule: flag a value below Q1 - 1.5 * IQR or above
-- Q3 + 1.5 * IQR, where the IQR is Q3 - Q1.
WITH quartiles AS (
  SELECT quantile_cont(total, 0.25) AS q1, quantile_cont(total, 0.75) AS q3
  FROM read_csv('orders.csv')
)
SELECT id, total
FROM read_csv('orders.csv'), quartiles
WHERE total < q1 - 1.5 * (q3 - q1) OR total > q3 + 1.5 * (q3 - q1)
ORDER BY id;
