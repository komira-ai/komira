-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS visit_id, 'Oslo' AS city
  UNION ALL SELECT 2, 'Lima'
  UNION ALL SELECT 3, 'Oslo'
  UNION ALL SELECT 4, 'Pune'
  UNION ALL SELECT 5, 'Lima'
  UNION ALL SELECT 6, 'Oslo'
  UNION ALL SELECT 7, 'Rome'
) TO 'visits.csv' (FORMAT csv, HEADER true);

-- GROUP BY the column, count(*) the rows. Pune and Rome both appear once,
-- so the city is a second sort key and the order is fixed.
SELECT city, count(*) AS n
FROM read_csv('visits.csv')
GROUP BY city
ORDER BY n DESC, city;

-- count(*) counts every row, and count(DISTINCT city) the values.
SELECT count(*) AS visits, count(DISTINCT city) AS cities
FROM read_csv('visits.csv');
