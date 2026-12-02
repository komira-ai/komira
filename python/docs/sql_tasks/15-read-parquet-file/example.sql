-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which Parquet stores as a null.
COPY (
  SELECT 3 AS id, 'Cy' AS name, NULLIF(0, 0) AS score
  UNION ALL SELECT 1, 'Ana', 9
  UNION ALL SELECT 2, 'Bo', 7
) TO 'people.parquet' (FORMAT parquet);

-- read_parquet names the file in the query. A null in the file reads as NULL.
SELECT * FROM read_parquet('people.parquet') ORDER BY id;

-- Choose the columns in the SELECT list.
SELECT name FROM read_parquet('people.parquet') ORDER BY name;

-- A file name in FROM reads it too.
SELECT count(*) AS n FROM 'people.parquet';
