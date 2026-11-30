-- The input file, made by COPY over a query of literal rows. Rows 1 and 2
-- are each written twice.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'Oslo' AS city
  UNION ALL SELECT 2, 'Bo', 'Rome'
  UNION ALL SELECT 1, 'Ana', 'Oslo'
  UNION ALL SELECT 3, 'Cy', 'Oslo'
  UNION ALL SELECT 2, 'Bo', 'Rome'
  UNION ALL SELECT 4, 'Ana', 'Lima'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- DISTINCT drops the rows that are equal on every column.
SELECT DISTINCT id, name, city
FROM read_csv('people.csv')
ORDER BY id;

-- One row per name: DISTINCT ON keeps the first row of each name under
-- the query's ORDER BY, here the highest id.
SELECT DISTINCT ON (name) id, name, city
FROM read_csv('people.csv')
ORDER BY name, id DESC;

-- Or number the rows of each name and keep number 1 with QUALIFY, a filter
-- over a window function's result. ORDER BY in the window chooses which
-- row of a name is kept.
SELECT id, name, city
FROM read_csv('people.csv')
QUALIFY row_number() OVER (PARTITION BY name ORDER BY id) = 1
ORDER BY id;

-- Keep only the rows that no other row equals: group on every column
-- and keep the groups of one row.
SELECT id, name, city
FROM read_csv('people.csv')
GROUP BY id, name, city
HAVING count(*) = 1
ORDER BY id;

-- How many rows are left once the copies are dropped.
SELECT count(*) AS rows_kept
FROM (SELECT DISTINCT id, name, city FROM read_csv('people.csv')) d;

-- Only the names: select the column first.
SELECT DISTINCT name
FROM read_csv('people.csv')
ORDER BY name;
