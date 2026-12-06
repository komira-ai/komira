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

-- Adding days works for a constant date: DATE '...' + INTERVAL is folded
-- to a date when the query is bound. Here it ends a range: the orders that
-- shipped in the week from 2028-02-27.
SELECT id
FROM read_csv('orders.csv')
WHERE ship_date BETWEEN DATE '2028-02-27' AND DATE '2028-02-27' + INTERVAL '7' DAY
ORDER BY id;
