-- The input file, made by COPY over a query of literal rows. Cy has no
-- score: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty
-- field and read_csv reads back as NULL.
COPY (
  SELECT 'Ana' AS name, 'red' AS team, 9 AS score
  UNION ALL SELECT 'Bo', 'blue', 7
  UNION ALL SELECT 'Cy', 'red', NULLIF(0, 0)
  UNION ALL SELECT 'Di', 'blue', 9
  UNION ALL SELECT 'Ed', 'red', 7
  UNION ALL SELECT 'Flo', 'blue', 5
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- ORDER BY lists the keys, each with its own direction. A NULL sorts last
-- in both directions unless the key says NULLS FIRST.
SELECT name, team, score
FROM read_csv('scores.csv')
ORDER BY team, score DESC;

-- NULLS FIRST moves the NULL score to the front, and name breaks the tie
-- between rows with the same score.
SELECT name, score
FROM read_csv('scores.csv')
ORDER BY score DESC NULLS FIRST, name;

-- Directions mix freely: team downwards, then score upwards, then name.
SELECT name, team, score
FROM read_csv('scores.csv')
ORDER BY team DESC, score, name;
