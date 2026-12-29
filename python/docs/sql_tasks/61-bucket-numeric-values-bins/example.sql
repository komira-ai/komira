-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 95 AS score
  UNION ALL SELECT 2, 72
  UNION ALL SELECT 3, 58
  UNION ALL SELECT 4, 88
  UNION ALL SELECT 5, 41
  UNION ALL SELECT 6, 79
  UNION ALL SELECT 7, 100
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- CASE WHEN gives each range a label. It takes the first branch that holds,
-- so the highest range comes first.
SELECT id,
  CASE WHEN score >= 90 THEN 'A' WHEN score >= 70 THEN 'B' ELSE 'C' END AS grade
FROM read_csv('scores.csv')
ORDER BY id;

-- Bins of equal width, here 20: score minus its remainder is the bin's start.
SELECT lo, count(*) AS n
FROM (SELECT score - score % 20 AS lo FROM read_csv('scores.csv')) AS b
GROUP BY lo
ORDER BY lo;
