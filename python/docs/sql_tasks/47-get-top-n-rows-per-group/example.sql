-- The input file, made by COPY over a query of literal rows: sales per rep,
-- in three regions.
COPY (
  SELECT 'east' AS region, 'Ana' AS rep, 120 AS amount
  UNION ALL SELECT 'east', 'Bo', 80
  UNION ALL SELECT 'east', 'Cy', 200
  UNION ALL SELECT 'east', 'Di', 150
  UNION ALL SELECT 'west', 'Ed', 90
  UNION ALL SELECT 'west', 'Flo', 60
  UNION ALL SELECT 'west', 'Gus', 300
  UNION ALL SELECT 'north', 'Hal', 50
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Number the rows in each group with ROW_NUMBER, then keep numbers up to 2.
SELECT region, rep, amount FROM (
  SELECT region, rep, amount,
    ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) AS rn
  FROM read_csv('sales.csv')) ranked
WHERE rn <= 2
ORDER BY region, amount DESC;

-- The same rows with QUALIFY, which filters on the window's result without
-- the subquery.
SELECT region, rep, amount
FROM read_csv('sales.csv')
QUALIFY ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) <= 2
ORDER BY region, amount DESC;
