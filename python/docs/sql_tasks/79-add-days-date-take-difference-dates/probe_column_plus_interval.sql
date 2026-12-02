-- The form komira does not have yet: add an INTERVAL to a date column
-- (komira-ai/komira#2388).
COPY (
  SELECT 1 AS id, '2027-01-30' AS order_date, '2027-02-12' AS ship_date
) TO 'orders.csv' (FORMAT csv, HEADER true);

SELECT id FROM read_csv('orders.csv') WHERE ship_date > order_date + INTERVAL '7' DAY;
