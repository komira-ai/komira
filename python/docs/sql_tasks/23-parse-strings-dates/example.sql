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

-- Any other format, here MM/DD/YYYY, is read as text.
COPY (
  SELECT 1 AS id, '09/15/2026' AS shipped
  UNION ALL SELECT 2, '10/20/2026'
  UNION ALL SELECT 3, '12/31/2026'
) TO 'us_orders.csv' (FORMAT csv, HEADER true);

-- Rebuild the text in ISO form with substr and concat, and write it to a
-- new file: read_csv reads that file's column as a date.
COPY (
  SELECT id,
    concat(substr(shipped, 7, 4), '-', substr(shipped, 1, 2), '-', substr(shipped, 4, 2)) AS shipped
  FROM read_csv('us_orders.csv')
  ORDER BY id
) TO 'us_orders_iso.csv' (FORMAT csv, HEADER true);

SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day
FROM read_csv('us_orders_iso.csv')
WHERE shipped < DATE '2026-12-01'
ORDER BY id;
