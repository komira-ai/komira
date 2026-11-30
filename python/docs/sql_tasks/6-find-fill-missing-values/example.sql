-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Oslo' AS city, 12 AS score, 3 AS qty
  UNION ALL SELECT 2, 'Bergen', 8, NULLIF(0, 0)
  UNION ALL SELECT 3, 'Lima', NULLIF(0, 0), NULLIF(0, 0)
  UNION ALL SELECT 4, 'Rome', NULLIF(0, 0), NULLIF(0, 0)
) TO 'readings.csv' (FORMAT csv, HEADER true);

-- IS NULL finds the rows with a missing value.
SELECT id
FROM read_csv('readings.csv')
WHERE score IS NULL
ORDER BY id;

-- count(*) counts the rows and count(column) the values that are not NULL,
-- so their difference is the number of missing values of each column.
SELECT count(*) - count(city) AS city_missing,
  count(*) - count(score) AS score_missing,
  count(*) - count(qty) AS qty_missing
FROM read_csv('readings.csv');

-- COALESCE puts a value where one is missing.
SELECT id, COALESCE(score, 0) AS score, COALESCE(qty, 0) AS qty
FROM read_csv('readings.csv')
ORDER BY id;

-- A column that says whether a value is present.
SELECT id, CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END AS has_score
FROM read_csv('readings.csv')
ORDER BY id;
