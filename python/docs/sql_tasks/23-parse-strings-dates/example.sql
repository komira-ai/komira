-- The input file, made by COPY over a query of literal rows: the dates
-- are text in ISO form, YYYY-MM-DD.
COPY (
  SELECT 1 AS id, '2026-09-15' AS shipped
  UNION ALL SELECT 2, '2026-10-01'
  UNION ALL SELECT 3, '2026-12-31'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- read_csv reads ISO text as a date, so the date functions and a
-- comparison with DATE '...' work on the column as it is read.
SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day,
  date_diff('day', DATE '2026-09-01', shipped) AS days
FROM read_csv('orders.csv')
WHERE shipped >= DATE '2026-10-01'
ORDER BY id;

-- Any other format, here MM/DD/YYYY, is read as text: all_varchar = true
-- keeps read_csv from detecting it as a date.
COPY (
  SELECT 1 AS id, '09/15/2026' AS shipped
  UNION ALL SELECT 2, '10/20/2026'
  UNION ALL SELECT 3, '12/31/2026'
) TO 'us_orders.csv' (FORMAT csv, HEADER true);

-- strptime(text, format) reads the text by a format of % directives, and
-- gives a TIMESTAMP.
SELECT id,
  year(strptime(shipped, '%m/%d/%Y')) AS year,
  month(strptime(shipped, '%m/%d/%Y')) AS month,
  day(strptime(shipped, '%m/%d/%Y')) AS day
FROM read_csv('us_orders.csv', all_varchar = true)
WHERE strptime(shipped, '%m/%d/%Y') < TIMESTAMP '2026-12-01 00:00:00'
ORDER BY id;

-- A column that mixes ISO dates with other text is read as text.
COPY (
  SELECT 1 AS id, '2026-09-15' AS shipped
  UNION ALL SELECT 2, 'unknown'
  UNION ALL SELECT 3, '2026-12-31'
) TO 'mixed_orders.csv' (FORMAT csv, HEADER true);

-- TRY_CAST(text AS DATE) gives the date, and NULL for text that is not one,
-- where CAST would fail the query on 'unknown'.
SELECT id, year(TRY_CAST(shipped AS DATE)) AS year,
  month(TRY_CAST(shipped AS DATE)) AS month
FROM read_csv('mixed_orders.csv')
ORDER BY id;
