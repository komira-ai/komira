-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'east' AS region, 9 AS score
  UNION ALL SELECT 2, 'west', 7
  UNION ALL SELECT 3, 'east', NULLIF(0, 0)
  UNION ALL SELECT 4, 'north', 5
  UNION ALL SELECT 5, 'west', 8
) TO 'items.csv' (FORMAT csv, HEADER true);

-- count(*) counts rows; count(column) counts the rows where it is not NULL.
SELECT count(*) AS n, count(score) AS scored
FROM read_csv('items.csv');

-- Per group: GROUP BY and count(*), sorted by the key.
SELECT region, count(*) AS n
FROM read_csv('items.csv')
GROUP BY region
ORDER BY region;

-- The rows that pass a filter: no row passes, and the count is one row, 0.
SELECT count(*) AS n
FROM read_csv('items.csv')
WHERE score > 100;
