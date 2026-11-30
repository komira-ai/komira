-- The input file, made by COPY over a query of literal rows. Prices are
-- whole numbers of cents.
COPY (
  SELECT 'ana' AS name, 1050 AS price, 4 AS qty
  UNION ALL SELECT 'bo', 325, 9
  UNION ALL SELECT 'cy', 800, 16
) TO 'items.csv' (FORMAT csv, HEADER true);

-- A function of a column is an expression in SELECT, and the engine runs it
-- over every value of the column.
SELECT name, upper(name) AS shout, length(name) AS letters,
  replace(name, 'a', '4') AS swapped, price * 2 AS double_price,
  abs(qty - 10) AS gap,
  CASE WHEN price > 500 THEN 'high' ELSE 'low' END AS band
FROM read_csv('items.csv')
ORDER BY name;

-- A function of a column can also filter rows, or feed an aggregate.
SELECT name
FROM read_csv('items.csv')
WHERE length(name) > 2
ORDER BY name;

SELECT sum(abs(qty - 10)) AS total_gap, max(length(name)) AS longest
FROM read_csv('items.csv');
