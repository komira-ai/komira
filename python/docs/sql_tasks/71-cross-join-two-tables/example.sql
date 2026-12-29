-- The two input files, made by COPY over a query of literal rows.
COPY (
  SELECT 'S' AS size
  UNION ALL SELECT 'M'
  UNION ALL SELECT 'L'
) TO 'sizes.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'red' AS color, 1 AS code
  UNION ALL SELECT 'blue', 2
) TO 'colors.csv' (FORMAT csv, HEADER true);

-- CROSS JOIN pairs every row of one table with every row of the other, and
-- takes no ON: 3 sizes and 2 colors give 6 rows.
SELECT s.size AS size, c.color AS color, c.code AS code
FROM read_csv('sizes.csv') AS s CROSS JOIN read_csv('colors.csv') AS c
ORDER BY size, color;

-- A comma between the tables, with no join condition, is the same join.
SELECT count(*) AS n
FROM read_csv('sizes.csv') AS s, read_csv('colors.csv') AS c;

-- When one side is empty, so is the cross join: no color has code 5.
SELECT count(*) AS n
FROM read_csv('sizes.csv') AS s
  CROSS JOIN (SELECT color FROM read_csv('colors.csv') WHERE code = 5) AS c;
