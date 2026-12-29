-- The input file, made by COPY over a query of literal rows. south sells
-- only caps, a product the pivots below do not list.
COPY (
  SELECT 'east' AS region, 'pen' AS product, 10 AS amount
  UNION ALL SELECT 'east', 'ink', 5
  UNION ALL SELECT 'west', 'pen', 7
  UNION ALL SELECT 'west', 'pen', 3
  UNION ALL SELECT 'north', 'ink', 9
  UNION ALL SELECT 'south', 'cap', 4
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- PIVOT: one column per listed product, one output row per region. A pair
-- that never occurs is NULL.
SELECT *
FROM read_csv('sales.csv') PIVOT (sum(amount) FOR product IN ('pen', 'ink'))
ORDER BY region;

-- count instead of sum: a pair that never occurs counts 0.
SELECT *
FROM read_csv('sales.csv') PIVOT (count(amount) FOR product IN ('pen', 'ink'))
ORDER BY region;

-- The same table with one conditional sum per new column; ELSE 0 turns a
-- missing pair into 0.
SELECT region,
  sum(CASE WHEN product = 'pen' THEN amount ELSE 0 END) AS pen,
  sum(CASE WHEN product = 'ink' THEN amount ELSE 0 END) AS ink
FROM read_csv('sales.csv')
GROUP BY region
ORDER BY region;
