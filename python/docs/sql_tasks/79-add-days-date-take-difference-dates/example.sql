-- The input file, made by COPY over a query of literal rows: orders with
-- the day each was placed and the day it shipped, as ISO text, which
-- read_csv reads back as a date.
COPY (
  SELECT 1 AS id, '2027-01-30' AS order_date, '2027-02-02' AS ship_date
  UNION ALL SELECT 2, '2028-02-27', '2028-03-01'
  UNION ALL SELECT 3, '2028-03-05', '2028-03-05'
  UNION ALL SELECT 4, '2026-12-30', '2027-01-03'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- date_diff('day', a, b) is the number of days from a to b, an integer.
-- The days of each date print as integers too.
SELECT id, month(order_date) AS month, day(order_date) AS day,
  date_diff('day', order_date, ship_date) AS days
FROM read_csv('orders.csv')
ORDER BY id;

-- A date column plus a number of days stays a date: order_date + 7 is a
-- week on. Plus an INTERVAL it is a timestamp; a month keeps the day of the
-- month, or takes the month's last day (2027-01-30 plus a month is
-- 2027-02-28). month() and day() read both.
SELECT id, day(order_date + 7) AS week_on_day,
  month(order_date + INTERVAL '1' MONTH) AS next_month,
  day(order_date + INTERVAL '1' MONTH) AS next_month_day
FROM read_csv('orders.csv')
ORDER BY id;

-- A shifted date column compares with another date column: the orders that
-- shipped more than three days after they were placed.
SELECT id
FROM read_csv('orders.csv')
WHERE ship_date > order_date + INTERVAL '3' DAY
ORDER BY id;

-- A constant date shifts the same way. Here it ends a range: the orders that
-- shipped in the week from 2028-02-27.
SELECT id
FROM read_csv('orders.csv')
WHERE ship_date BETWEEN DATE '2028-02-27' AND DATE '2028-02-27' + INTERVAL '7' DAY
ORDER BY id;
