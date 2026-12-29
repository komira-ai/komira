-- The input file, made by COPY over a query of literal rows. Prices are
-- whole numbers of cents.
COPY (
  SELECT 'pen' AS item, 5 AS qty, 1 AS spare, 250 AS price
  UNION ALL SELECT 'ink', 3, 0, 725
  UNION ALL SELECT 'pad', 4, 2, 600
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- Each computed column is an expression with an alias in SELECT. An
-- integer plus or times an integer is an integer, and // divides two
-- integers and drops the remainder.
SELECT item, qty + spare AS stock, price * qty AS total,
  (qty + spare) // 2 AS half
FROM read_csv('orders.csv')
ORDER BY item;

-- A computed column can feed another one through a subquery in FROM.
SELECT item, stock, stock * 2 AS doubled
FROM (SELECT item, qty + spare AS stock FROM read_csv('orders.csv')) AS t
ORDER BY item;
