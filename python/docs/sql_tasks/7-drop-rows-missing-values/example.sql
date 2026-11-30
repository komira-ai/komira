-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 9 AS score, 31 AS age
  UNION ALL SELECT 2, NULLIF(0, 0), 25
  UNION ALL SELECT 3, 7, NULLIF(0, 0)
  UNION ALL SELECT 4, NULLIF(0, 0), NULLIF(0, 0)
) TO 'people.csv' (FORMAT csv, HEADER true);

-- Keep the rows with no missing value: test every column with IS NOT NULL.
SELECT id, score, age
FROM read_csv('people.csv')
WHERE score IS NOT NULL AND age IS NOT NULL
ORDER BY id;

-- Test one column only: the rows whose score is present.
SELECT id, score, age
FROM read_csv('people.csv')
WHERE score IS NOT NULL
ORDER BY id;

-- OR keeps a row that has a value in at least one of the columns.
SELECT id
FROM read_csv('people.csv')
WHERE score IS NOT NULL OR age IS NOT NULL
ORDER BY id;
