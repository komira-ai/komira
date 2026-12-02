-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 'east' AS region, 'Ana' AS rep, 120 AS amount
  UNION ALL SELECT 'east', 'Bo', 80
  UNION ALL SELECT 'west', 'Cy', 50
  UNION ALL SELECT 'west', 'Di', 150
  UNION ALL SELECT 'west', 'Ed', 100
  UNION ALL SELECT 'north', 'Flo', 200
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- SUM(amount) OVER (PARTITION BY region) is each row's group total, beside
-- the row, and the division reads it in the same SELECT. round() gives a
-- whole percent, a DOUBLE, which the cast makes an integer.
SELECT region, rep, amount,
  SUM(amount) OVER (PARTITION BY region) AS total,
  CAST(round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region)) AS BIGINT) AS pct
FROM read_csv('sales.csv')
ORDER BY region, rep;

-- One decimal: the percent in tenths, as an integer, written as text with a
-- point before its last digit. concat() joins the parts; none is NULL here.
SELECT region, rep,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS pct
FROM (
  SELECT region, rep,
    CAST(round(amount * 1000.0 / SUM(amount) OVER (PARTITION BY region)) AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS shares
ORDER BY region, rep;

-- OVER () with no partition is the grand total: each row's percent of all.
SELECT rep, amount,
  CAST(round(amount * 100.0 / SUM(amount) OVER ()) AS BIGINT) AS pct_of_all
FROM read_csv('sales.csv')
ORDER BY rep;
