-- The input file, made by COPY over a query of literal rows: the dates are
-- ISO text (YYYY-MM-DD), which read_csv reads as a date.
COPY (
  SELECT 1 AS id, 'pen' AS item, '2026-09-01' AS order_date
  UNION ALL SELECT 2, 'ink', '2026-09-03'
  UNION ALL SELECT 3, 'pad', '2026-09-05'
  UNION ALL SELECT 4, 'pen', '2026-09-07'
  UNION ALL SELECT 5, 'cap', '2026-09-10'
  UNION ALL SELECT 6, 'ink', '2026-09-12'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- BETWEEN keeps both ends. The query prints the day of each date.
SELECT id, item, day(order_date) AS day
FROM read_csv('orders.csv')
WHERE order_date BETWEEN DATE '2026-09-03' AND DATE '2026-09-07'
ORDER BY id;

-- Half-open: from a date up to, not including, seven days later.
SELECT id
FROM read_csv('orders.csv')
WHERE order_date >= DATE '2026-09-05'
  AND order_date < DATE '2026-09-05' + INTERVAL '7' DAY
ORDER BY id;

-- A range that holds no date answers no row.
SELECT id
FROM read_csv('orders.csv')
WHERE order_date BETWEEN DATE '2026-10-01' AND DATE '2026-10-31'
ORDER BY id;
