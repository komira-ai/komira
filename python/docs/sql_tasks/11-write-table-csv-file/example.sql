-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty cell.
COPY (
  SELECT 1 AS id, 'north' AS region, 2 AS qty, 25 AS amount
  UNION ALL SELECT 2, 'south', 5, NULLIF(0, 0)
  UNION ALL SELECT 3, 'north', 3, 45
  UNION ALL SELECT 4, 'east', 1, 10
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- COPY writes a query's rows to a CSV file and answers how many it wrote.
COPY (
  SELECT id, region, amount
  FROM read_csv('sales.csv')
  WHERE region <> 'east'
  ORDER BY id
) TO 'out.csv' (FORMAT csv, HEADER true);

-- SQL cannot print a file's text, so read the file back.
SELECT id, region, amount
FROM read_csv('out.csv')
ORDER BY id;

-- Any query can be written: here the totals of each region.
COPY (
  SELECT region, sum(qty) AS qty
  FROM read_csv('sales.csv')
  GROUP BY region
  ORDER BY region
) TO 'totals.csv' (FORMAT csv, HEADER true);

SELECT region, qty
FROM read_csv('totals.csv')
ORDER BY region;
