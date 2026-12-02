-- The input file, made by COPY over a query of literal rows: sales per day.
COPY (
  SELECT 1 AS day_no, 10 AS sales
  UNION ALL SELECT 2, 20
  UNION ALL SELECT 3, 60
  UNION ALL SELECT 4, 40
  UNION ALL SELECT 5, 50
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- avg over the row and the two before it, in day order: the first rows
-- average over the rows there are. The average is a DOUBLE, so the inner
-- query keeps it in whole tenths, and the outer one writes the tenths as
-- text with a point before the last digit.
SELECT day_no, sales,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS avg3
FROM (
  SELECT day_no, sales,
    CAST(round(avg(sales) OVER (ORDER BY day_no
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) * 10) AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS rolled
ORDER BY day_no;

-- count over the same window says how many rows each average read: keep
-- the rows whose window is full to average over exactly three days.
SELECT day_no, n,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS avg3
FROM (
  SELECT day_no,
    count(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS n,
    CAST(round(avg(sales) OVER (ORDER BY day_no
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) * 10) AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS rolled
WHERE n = 3
ORDER BY day_no;
