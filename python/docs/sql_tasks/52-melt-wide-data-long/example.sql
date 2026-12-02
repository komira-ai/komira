-- The input file, made by COPY over a query of literal rows: one row per
-- name, one column per quarter. Bo has no q2 score: NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 'Ana' AS name, 10 AS q1, 20 AS q2, 30 AS q3
  UNION ALL SELECT 'Bo', 5, NULLIF(0, 0), 7
  UNION ALL SELECT 'Cy', 1, 2, 3
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- UNPIVOT: one row per name and listed column. The column's name goes into
-- quarter and its value into score; a NULL score gives no row.
SELECT *
FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1, q2, q3))
ORDER BY name, quarter;

-- INCLUDE NULLS keeps Bo's missing q2 as a row with a NULL score.
SELECT *
FROM read_csv('scores.csv') UNPIVOT INCLUDE NULLS (score FOR quarter IN (q1, q2, q3))
ORDER BY name, quarter;

-- AS gives a column's row its own label, and a column not listed (q3) stays
-- a column, repeated on each of its name's rows.
SELECT *
FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1 AS 'first', q2 AS 'second'))
ORDER BY name, quarter;

-- The same rows by hand: one SELECT per column, stacked with UNION ALL, which
-- keeps the NULL score.
SELECT name, 'q1' AS quarter, q1 AS score FROM read_csv('scores.csv')
UNION ALL SELECT name, 'q2', q2 FROM read_csv('scores.csv')
UNION ALL SELECT name, 'q3', q3 FROM read_csv('scores.csv')
ORDER BY name, quarter;
