-- The input file, made by COPY over a query of literal rows: sales per store
-- and day, not in order. South sells twice on day 2, and north's day 4 has no
-- amount: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 'north' AS store, 2 AS day, 30 AS amount
  UNION ALL SELECT 'south', 1, 5
  UNION ALL SELECT 'north', 1, 10
  UNION ALL SELECT 'south', 2, 15
  UNION ALL SELECT 'north', 3, 20
  UNION ALL SELECT 'south', 2, 25
  UNION ALL SELECT 'north', 4, NULLIF(0, 0)
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- One running total per store: the window adds each row to the rows before
-- it in its partition. amount breaks the tie between south's two day-2 rows,
-- so the order, and each running total, is fixed.
SELECT store, day, amount,
  SUM(amount) OVER (PARTITION BY store ORDER BY day, amount
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
FROM read_csv('sales.csv')
ORDER BY store, day, amount;

-- Without ROWS, the default frame takes rows with equal ORDER BY values as
-- one step: both of south's day-2 rows get the total through day 2.
SELECT store, day, amount,
  SUM(amount) OVER (PARTITION BY store ORDER BY day) AS through_day
FROM read_csv('sales.csv')
ORDER BY store, day, amount;
