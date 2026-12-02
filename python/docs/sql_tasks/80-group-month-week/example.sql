-- The input file, made by COPY over a query of literal rows: orders with
-- the day each was placed, as ISO text, which read_csv reads as a date.
COPY (
  SELECT 1 AS order_id, '2026-09-08' AS order_date, 10 AS amount
  UNION ALL SELECT 2, '2026-09-21', 20
  UNION ALL SELECT 3, '2026-09-24', 5
  UNION ALL SELECT 4, '2026-10-05', 40
  UNION ALL SELECT 5, '2026-10-07', 15
  UNION ALL SELECT 6, '2026-10-31', 30
  UNION ALL SELECT 7, '2026-11-01', 25
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- date_trunc('month', d) is the first day of d's month: GROUP BY it counts
-- the orders of each month. The outer query prints the month's parts and
-- ORDER BY sorts the months by date.
SELECT year(month_start) AS year, month(month_start) AS month, n, total
FROM (
  SELECT month_start, count(*) AS n, sum(amount) AS total
  FROM (SELECT date_trunc('month', order_date) AS month_start, amount FROM read_csv('orders.csv'))
  GROUP BY month_start
)
ORDER BY month_start;

-- date_trunc('week', d) is the Monday that starts d's week. Sunday
-- 2026-11-01 is in November's group above, and in the week of Monday
-- 2026-10-26 here.
SELECT year(week_start) AS year, month(week_start) AS month, day(week_start) AS day, n, total
FROM (
  SELECT week_start, count(*) AS n, sum(amount) AS total
  FROM (SELECT date_trunc('week', order_date) AS week_start, amount FROM read_csv('orders.csv'))
  GROUP BY week_start
)
ORDER BY week_start;

-- The same months with the year and the month as two columns of their
-- own, grouped by both.
SELECT year(order_date) AS year, month(order_date) AS month, count(*) AS n
FROM read_csv('orders.csv')
GROUP BY year(order_date), month(order_date)
ORDER BY year, month;
