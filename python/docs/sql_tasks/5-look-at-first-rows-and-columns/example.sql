-- The input file, made by COPY over a query of literal rows. The last
-- fare is missing: NULLIF(0, 0) is an integer NULL, which COPY writes as
-- an empty field.
COPY (
  SELECT 1 AS id, 'Oslo' AS city, 3 AS km, 12 AS fare
  UNION ALL SELECT 2, 'Lima', 8, 20
  UNION ALL SELECT 3, 'Oslo', 5, 7
  UNION ALL SELECT 4, 'Rome', 2, 30
  UNION ALL SELECT 5, 'Lima', 11, NULLIF(0, 0)
) TO 'trips.csv' (FORMAT csv, HEADER true);

-- The row count: count(*) counts the rows. read_csv reads the file in
-- the query itself.
SELECT count(*) AS n FROM read_csv('trips.csv');

-- The first rows: ORDER BY with LIMIT. Without ORDER BY, LIMIT returns
-- some rows, not the first ones.
SELECT * FROM read_csv('trips.csv') ORDER BY id LIMIT 2;

-- The columns: LIMIT 0 returns no rows, and the result still names the
-- columns of the file.
SELECT * FROM read_csv('trips.csv') LIMIT 0;

-- count(column) counts the values that are not NULL, so it shows the
-- missing fare.
SELECT count(*) AS rows_total, count(fare) AS fare_values
FROM read_csv('trips.csv');
