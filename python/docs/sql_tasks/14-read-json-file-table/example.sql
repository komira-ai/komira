-- The input file, made by COPY over a query of literal rows: FORMAT json
-- writes JSON Lines, one object per line. NULLIF(0, 0) is an integer NULL,
-- which COPY writes as null.
COPY (
  SELECT 1 AS id, 'ana' AS name, 9 AS score
  UNION ALL SELECT 2, 'bo', 7
  UNION ALL SELECT 3, 'cy', NULLIF(0, 0)
) TO 'people.jsonl' (FORMAT json);

-- read_json reads the file as a table: the column names and types come from the file.
SELECT id, name, score
FROM read_json('people.jsonl')
ORDER BY id;

-- A table from a file is queried like any other.
SELECT count(*) AS n, count(score) AS scored, max(score) AS best
FROM read_json('people.jsonl');

-- A bare file name in FROM reads the same file.
SELECT name
FROM 'people.jsonl'
WHERE score IS NULL;
