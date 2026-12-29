-- The input file, made by COPY over a query of literal rows: daily sales,
-- one row per step t.
COPY (
  SELECT 1 AS t, 10 AS sales
  UNION ALL SELECT 2, 13
  UNION ALL SELECT 3, 13
  UNION ALL SELECT 4, 9
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- lag looks at the previous row in the window's order, lead at the next
-- one; both read NULL where there is no such row. The change from the
-- previous row is the value minus its lag.
SELECT t, sales,
  lag(sales) OVER (ORDER BY t) AS prev,
  lead(sales) OVER (ORDER BY t) AS nxt,
  sales - lag(sales) OVER (ORDER BY t) AS change
FROM read_csv('sales.csv')
ORDER BY t;

-- The change as a whole percent of the previous value (round() gives a
-- DOUBLE, which the cast makes an integer), and the direction as a word.
SELECT t, sales,
  CAST(round((sales - prev) * 100.0 / prev) AS BIGINT) AS pct,
  CASE WHEN prev IS NULL THEN 'first'
    WHEN sales > prev THEN 'up'
    WHEN sales < prev THEN 'down'
    ELSE 'same' END AS direction
FROM (
  SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev
  FROM read_csv('sales.csv')
) AS steps
ORDER BY t;
