-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 72 AS score
  UNION ALL SELECT 2, 'Bo', 95
  UNION ALL SELECT 3, 'Cy', 60
  UNION ALL SELECT 4, 'Di', 88
  UNION ALL SELECT 5, 'Ed', 79
  UNION ALL SELECT 6, 'Flo', 91
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- The first N: sort, then LIMIT N. Here the three best scores.
SELECT * FROM read_csv('scores.csv') ORDER BY score DESC LIMIT 3;

-- The last N: sort the other way, then LIMIT N; they come out last first.
SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2;

-- The last N in their own order: the same query as a subquery, sorted back.
SELECT * FROM (
  SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2
) ORDER BY id;

-- OFFSET skips rows before LIMIT counts: the third and fourth by id.
SELECT * FROM read_csv('scores.csv') ORDER BY id LIMIT 2 OFFSET 2;

-- A LIMIT past the end gives every row there is, and no error.
SELECT count(*) AS n FROM (SELECT * FROM read_csv('scores.csv') LIMIT 100);
