-- A stand-in for a big file: 6 sales rows, id,region,cents, made by COPY.
-- A cents of 0 marks a test row that must not be loaded.
COPY (
  SELECT 1 AS id, 'north' AS region, 120 AS cents
  UNION ALL SELECT 2, 'south', 340
  UNION ALL SELECT 3, 'east', 0
  UNION ALL SELECT 4, 'north', 75
  UNION ALL SELECT 5, 'west', 410
  UNION ALL SELECT 6, 'south', 0
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- The rows a load would write: the test rows are dropped in the query.
SELECT count(*) AS loaded, sum(cents) AS total
FROM read_csv('sales.csv')
WHERE cents > 0;

-- The same rows, summarized by region.
SELECT region, count(*) AS n, sum(cents) AS total
FROM read_csv('sales.csv')
WHERE cents > 0
GROUP BY region
ORDER BY region;
