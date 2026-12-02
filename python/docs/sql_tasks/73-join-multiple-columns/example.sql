-- The two input files, made by COPY over a query of literal rows. West pear
-- has no price, and north apple has no sales.
COPY (
  SELECT 'east' AS region, 'apple' AS product, 10 AS units
  UNION ALL SELECT 'east', 'pear', 5
  UNION ALL SELECT 'west', 'apple', 7
  UNION ALL SELECT 'west', 'pear', 3
) TO 'sales.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'east' AS region, 'apple' AS product, 2 AS price
  UNION ALL SELECT 'east', 'pear', 4
  UNION ALL SELECT 'west', 'apple', 3
  UNION ALL SELECT 'north', 'apple', 9
) TO 'prices.csv' (FORMAT csv, HEADER true);

-- Put every key in ON, joined with AND. The inner join drops west pear and
-- north apple, which have no partner.
SELECT s.region AS region, s.product AS product, s.units AS units,
  p.price AS price
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  ON s.region = p.region AND s.product = p.product
ORDER BY s.region, s.product;

-- Keys spelled alike on both sides can go in USING, which keeps one copy of
-- each.
SELECT region, product, units, price
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  USING (region, product)
ORDER BY region, product;

-- A LEFT JOIN on both keys keeps every sale: west pear's price is NULL.
SELECT s.region AS region, s.product AS product, s.units AS units,
  p.price AS price
FROM read_csv('sales.csv') AS s LEFT JOIN read_csv('prices.csv') AS p
  ON s.region = p.region AND s.product = p.product
ORDER BY s.region, s.product;

-- On product alone, each sale matches the price of every region that sells
-- it: 2 apple sales times 3 apple prices, plus 2 pear sales times 1, is 8.
SELECT count(*) AS n
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  ON s.product = p.product;
