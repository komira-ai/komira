-- The input file, made by COPY over a query of literal rows: one row per name
-- and quarter. Bo has no q2 and Cy no q3, and Cy has two q2 rows.
COPY (
  SELECT 'Ana' AS name, 'q1' AS quarter, 10 AS score
  UNION ALL SELECT 'Ana', 'q2', 20
  UNION ALL SELECT 'Ana', 'q3', 30
  UNION ALL SELECT 'Bo', 'q1', 5
  UNION ALL SELECT 'Bo', 'q3', 7
  UNION ALL SELECT 'Cy', 'q1', 1
  UNION ALL SELECT 'Cy', 'q2', 2
  UNION ALL SELECT 'Cy', 'q2', 4
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- PIVOT: one column per listed quarter, one row per name. A name with no row
-- for a quarter gets NULL; max keeps the larger of Cy's two q2 scores.
SELECT *
FROM read_csv('scores.csv') PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))
ORDER BY name;

-- sum adds Cy's two q2 scores. q4, listed but in no row, is a column of NULLs.
SELECT *
FROM read_csv('scores.csv') PIVOT (sum(score) FOR quarter IN ('q1', 'q2', 'q3', 'q4'))
ORDER BY name;

-- The same table by hand: one aggregate over CASE WHEN per new column,
-- grouped by the row key.
SELECT name,
  max(CASE WHEN quarter = 'q1' THEN score END) AS q1,
  max(CASE WHEN quarter = 'q2' THEN score END) AS q2,
  max(CASE WHEN quarter = 'q3' THEN score END) AS q3
FROM read_csv('scores.csv')
GROUP BY name
ORDER BY name;
