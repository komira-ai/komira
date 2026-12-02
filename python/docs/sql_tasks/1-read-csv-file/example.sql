-- A small CSV file to read, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'Oslo' AS city, 9 AS score
  UNION ALL SELECT 2, 'Bo', 'Lima', 7
  UNION ALL SELECT 3, 'Cy', 'Oslo', NULLIF(0, 0)
) TO 'people.csv' (FORMAT csv, HEADER true);

-- read_csv reads the file in the query: the column names come from the
-- header line and the types from the rows, and an empty field reads as
-- NULL.
SELECT * FROM read_csv('people.csv') ORDER BY id;

-- The header line and the delimiter can be named: header = false reads
-- every line as a row, with the columns named column0, column1, ...
SELECT column0, column1
FROM read_csv('people.csv', header = false, delim = ',')
ORDER BY column0;
